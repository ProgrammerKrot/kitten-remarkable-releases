import QtQuick
import "Kitten.js" as Kitten

// SmartKitten for the tablet: your account, your projects, and this tablet's documents going into them.
// The look follows the web board (light theme), the sizes follow a finger and an e-ink screen: big targets,
// pages instead of scrolling, no animations.
Rectangle {
    id: root
    anchors.fill: parent
    color: "white"

    signal close
    function unloading() {}

    readonly property real u: Math.max(width, 600) / 100
    readonly property color ink: "#0b0f0d"
    readonly property color dim: "#56605b"
    readonly property color line: "#c9cfcb"
    readonly property color soft: "#f4f6f5"
    readonly property color green: "#0c9a5e"
    readonly property color deep: "#265c3c"
    readonly property color red: "#c5282d"

    property string page: "start"      // start, login, tablet, files, drawings, projects, account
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
        if (error.signedOut && page !== "login") { user = {}; page = "login"; }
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
                memory = state; notebooks = state.notebooks || [];
                const back = state.page || "tablet"; delete state.page;
                loadProjects(function () {
                    say("");
                    const last = projects.filter(function (p) { return p.id === memory.project; })[0];
                    if (last) { project = last; folder = memory.folder || ""; go(back); }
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
        say(""); keyboard = ""; chosen = null; armed = ""; pending = null;
        if (p === "files" && !project) p = "projects";
        page = p;
        if (p === "tablet") loadLibrary();
        if (p === "files") loadDocuments();
        if (p === "projects") loadProjects(null);
        if (p === "drawings") loadNotebooks();
        if (p === "account") loadTablet();
    }
    function loadProjects(then) {
        Kitten.findProjects(function (r, error) {
            if (error) { trouble(error); return; }
            const found = r.items.filter(function (p) { return !p.archived_at; });
            if (JSON.stringify(found) !== JSON.stringify(projects)) projects = found; // a list under the finger stays as it is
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
    property var pending: null         // what Upload was tapped for, while the project is being chosen
    function folderIn(p) { return project && p.id === project.id && folder ? folder : Kitten.UPLOAD_FOLDER; }
    function ask(items) {
        if (sending || !items.length) return;
        say(""); whereTo.space = project ? project.space_type : "personal"; wherePager.idx = 0;
        pending = items; loadProjects(null);
    }
    function send(items, to) {
        if (sending || !items.length) return;
        pending = null; sending = true; stopping = false; say("Reading the library...");
        const base = folderIn(to);
        Kitten.collect(items, function (list, error) {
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
                Kitten.storeProjectPdf(to.id, Kitten.normalizePath(base + "/" + (d.dir || "")).replace(/\/$/, ""), Kitten.pdfName(d.name), d.id,
                    (memory.sent || {})[key] || null, function (made, error) {
                        const r = Object.assign({}, results);
                        if (error) { failed++; last = error; r[d.id] = "Not sent"; }
                        else { added++; r[d.id] = "In SmartKitten"; const sent = memory.sent || {}; sent[key] = made.id; memory.sent = sent; const copies = memory.copies || {}; copies[made.id] = { id: d.id, asset: made.asset }; remembered("copies", copies); }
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
    function openFile(entry) {
        say("");
        if (/\.(pdf|epub)$/i.test(entry.name)) writeOn(entry);
        else if (entry.kind === "note") { chosen = entry; openText(entry); }
        else if (entry.kind === "image") { chosen = entry; picture.source = Kitten.imageUrl(entry.doc.source_asset_id); readerKind = "image"; }
        else say("This type opens only on the website.");
    }
    // A project file is written on in a copy on this tablet. The copy is used again until the file changes in the project.
    function writeOn(entry) {
        if (busy || sending || !haveEditor()) return;
        const doc = entry.doc, asset = doc.source_asset_id, to = project.id, copies = memory.copies || {};
        const copy = copies[doc.id];
        if (copy && copy.asset === asset && editor.item.nameOf(copy.id) !== "") { write(copy.id, entry.name, "pdf"); return; }
        busy = true; say("Getting " + entry.name + " from the project...");
        Kitten.toLibrary(asset, Kitten.cleanName(entry.name), function (id, error) {
            busy = false;
            if (error) { trouble(error); return; }
            copies[doc.id] = { id: id, asset: asset }; memory.copies = copies;
            // what is written goes back into the same file; an EPUB goes back as a new PDF
            if (entry.kind === "pdf") { const sent = memory.sent || {}; sent[to + ":" + id] = doc.id; memory.sent = sent; }
            write(id, entry.name, "pdf");
        });
    }

    // ---------------------------------------------------------------- writing, in reMarkable's own editor
    property var notebooks: []         // opened from here, newest first: [{ id, name, type }]
    Loader { id: editor; active: false; source: "Native.qml" }
    function haveEditor() {
        editor.active = true;
        if (editor.item) return true;
        trouble({ message: "This version of the tablet's software does not let the app make notebooks. Make one in My files and upload it from Tablet." });
        return false;
    }
    function loadNotebooks() {         // renamed and deleted ones follow the tablet's library
        if (!haveEditor()) return;
        notebooks = notebooks.map(function (n) { return { id: n.id, name: editor.item.nameOf(n.id), type: n.type }; }).filter(function (n) { return n.name !== ""; });
    }
    // reMarkable's main screen, the layer of AppLoad windows on it, and our own window
    function tabletScreen() {
        const up = [root];
        while (up[0] && !up[0].windowNavigator) up.unshift(up[0].parent);
        return up[0] ? { main: up[0], layer: up[1], ours: up[2] } : null;
    }
    function newNotebook() {
        if (busy || !haveEditor()) return;
        const screen = tabletScreen(), now = new Date(), two = function (n) { return (n < 10 ? "0" : "") + n; };
        if (!screen) { trouble({ message: "The tablet's editor was not found." }); return; }
        const name = "Drawing " + now.getFullYear() + "-" + two(now.getMonth() + 1) + "-" + two(now.getDate()) + " " + two(now.getHours()) + "." + two(now.getMinutes());
        let id;
        try { id = editor.item.create(name, screen.main.explorer.rootId().toString()); }
        catch (e) { console.warn("SmartKitten: no new notebook: " + e); trouble({ message: "Could not make a notebook: " + e.message }); return; }
        write(id, name, "notebook");
    }
    function write(id, name, type) {   // open a document of this tablet
        const screen = tabletScreen();
        if (busy || sending) return;
        if (!screen) { trouble({ message: "The tablet's editor was not found." }); return; }
        busy = true;
        notebooks = [{ id: id, name: name, type: type }].concat(notebooks.filter(function (n) { return n.id !== id; })).slice(0, 40);
        memory.notebooks = notebooks; memory.page = "drawings"; // come back to this page
        Kitten.saveState(memory, function () {
            busy = false;
            screen.main.windowNavigator.open("legacydevice/window/main", { documentId: id });
            // other app windows would cover the page: KittyCat closes, the rest shrink to their title bars
            Array.from(screen.layer.children).forEach(function (w) {
                if (w === screen.ours) return;
                const menu = named(w, "kittycat");
                if (menu) menu.close(); else if (w.minimized === false) w.minimized = true;
            });
            root.close();
        });
    }
    function named(item, name) {
        if (item.objectName === name) return item;
        for (let i = 0; i < item.children.length; i++) { const found = named(item.children[i], name); if (found) return found; }
        return null;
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
    property string keyboard: ""       // "", email, password
    function typed(t) { if (keyboard === "email") email += t; else password += t; }
    function erased() {
        if (keyboard === "email") email = email.slice(0, -1); else password = password.slice(0, -1);
    }
    function entered() {
        if (keyboard === "email") keyboard = "password";
        else signIn();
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
            Pic { visible: b.pic !== ""; name: b.pic && b.light ? b.pic.replace(/-c$/, "") + "-w" : b.pic; anchors.verticalCenter: parent.verticalCenter; opacity: b.off ? 0.35 : 1 }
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
        property string more: ""       // icon at the end: "right" goes deeper, "pen" opens for writing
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
        Pic { id: ch; name: ln.more; width: ln.more ? root.u * 2.6 : 1; anchors { right: parent.right; rightMargin: root.u; verticalCenter: parent.verticalCenter } }
    }
    component Spaces: Row {            // personal, shared, organization
        id: sp
        property string space: ""
        signal picked(string s)
        spacing: root.u
        Repeater {
            model: [["personal", "Personal"], ["shared", "Shared"], ["organization", "Organization"]]
            delegate: Btn { on: sp.space === modelData[0]; label: modelData[1] + "  " + projects.filter(function (p) { return p.space_type === modelData[0]; }).length; onTapped: sp.picked(modelData[0]) }
        }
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
                Pic { name: "right"; width: root.u * 2.6; rotation: 90; anchors.verticalCenter: parent.verticalCenter }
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
                    model: [["projects", "folder", "Projects"], ["files", "file", "Files"], ["tablet", "tablet", "Tablet"], ["drawings", "pen", "Draw"], ["account", "user", "Account"]]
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
                Label { y: root.u * 8.6; width: parent.width; text: "Tap to write. Tick and tap Upload to send to a project."; color: root.dim }
                Column {
                    y: card.listTop - root.u * 2; width: parent.width
                    Repeater {
                        model: library.slice(tabletPager.idx * card.per, (tabletPager.idx + 1) * card.per)
                        delegate: Line {
                            tick: true; ticked: !!picked[modelData.id]; more: modelData.folder ? "right" : "pen"
                            pic: modelData.folder ? "folder-c" : modelData.type === "notebook" ? "note-c" : "pdf-c"
                            title: modelData.name
                            info: results[modelData.id] || (modelData.folder ? "" : modelData.type)
                            infoColor: results[modelData.id] === "Not sent" ? root.red : results[modelData.id] ? root.green : root.dim
                            onBoxTapped: if (!sending) pick(modelData, !ticked)
                            onTapped: { if (sending) return; if (modelData.folder) { trail = trail.concat([{ id: modelData.id, name: modelData.name }]); loadLibrary(); } else write(modelData.id, modelData.name, modelData.type); }
                        }
                    }
                }
                Empty { visible: library.length === 0; title: libraryLoading ? "Reading the library..." : bad ? "The library is not available" : "This folder is empty"; hint: bad && !libraryLoading ? "Tap Tablet to try again." : "" }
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
                    Btn { pic: "pen"; label: "Draw"; off: busy; onTapped: newNotebook() }
                    Btn { pic: "refresh"; onTapped: { say(""); loadDocuments(); } }
                }
                Column {
                    y: card.listTop - root.u * 2; width: parent.width
                    Repeater {
                        model: entries.slice(filesPager.idx * card.per, (filesPager.idx + 1) * card.per)
                        delegate: Line {
                            pic: modelData.kind + (modelData.kind === "file" ? "" : "-c"); title: modelData.name; more: modelData.kind === "folder" ? "right" : /\.(pdf|epub)$/i.test(modelData.name) ? "pen" : ""
                            info: modelData.doc ? sizeText(modelData.doc.source_size_bytes) + "   " + when(modelData.doc.updated_at) : ""
                            onTapped: { if (modelData.kind === "folder") openFolder(folder ? folder + "/" + modelData.name : modelData.name); else openFile(modelData); }
                        }
                    }
                }
                Empty { visible: entries.length === 0; title: documentsLoading ? "Loading files..." : "No files yet"; hint: documentsLoading ? "" : "Add documents from this tablet, or tap Draw to write something." }
            }

            // ---- drawings
            Item {
                anchors { fill: parent; margins: root.u * 2 }
                visible: page === "drawings"
                Label { text: "Draw"; font { pixelSize: root.u * 3.4; bold: true } }
                Row {
                    y: root.u * 7; spacing: root.u * 1.4
                    Btn { on: true; off: busy; pic: "plus"; label: "New notebook"; onTapped: newNotebook() }
                    Label { text: "opens in the tablet's own editor"; color: root.dim; anchors.verticalCenter: parent.verticalCenter }
                }
                Column {
                    y: card.listTop - root.u * 2; width: parent.width
                    Repeater {
                        model: notebooks.slice(notebooksPager.idx * card.per, (notebooksPager.idx + 1) * card.per)
                        delegate: Item {
                            width: parent.width; height: root.u * 7.6
                            Line {
                                width: parent.width - up.width - root.u; pic: modelData.type === "notebook" ? "note-c" : "pdf-c"; title: modelData.name
                                info: results[modelData.id] || (project && (memory.sent || {})[project.id + ":" + modelData.id] ? "In this project" : "")
                                infoColor: results[modelData.id] === "Not sent" ? root.red : results[modelData.id] ? root.green : root.dim
                                onTapped: write(modelData.id, modelData.name, modelData.type)
                            }
                            Btn { id: up; anchors { right: parent.right; verticalCenter: parent.verticalCenter } off: sending; pic: "upload"; label: "Upload"; onTapped: ask([{ id: modelData.id, name: modelData.name, folder: false, dir: "" }]) }
                        }
                    }
                }
                Empty { visible: notebooks.length === 0; title: "Nothing written yet"; hint: "Start a notebook, or tap a document in Tablet or Files to write on it. Then come back here and tap Upload." }
            }

            // ---- projects
            Item {
                id: projectsPage
                anchors { fill: parent; margins: root.u * 2 }
                visible: page === "projects"
                property string space: "personal"
                readonly property var list: projects.filter(function (p) { return p.space_type === space; })
                Label { text: "Projects"; font { pixelSize: root.u * 3.4; bold: true } }
                Spaces { y: root.u * 7; space: projectsPage.space; onPicked: function (s) { projectsPage.space = s; projectsPager.idx = 0; } }
                Column {
                    y: card.listTop - root.u * 2; width: parent.width
                    Repeater {
                        model: projectsPage.list.slice(projectsPager.idx * card.per, (projectsPager.idx + 1) * card.per)
                        delegate: Line { pic: "folder-c"; title: modelData.name; info: when(modelData.updated_at); more: "right"; selected: project !== null && project.id === modelData.id; onTapped: if (!sending) openProject(modelData) }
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
                    Pager { id: filesPager; visible: page === "files" && pages > 1; count: entries.length; per: card.per }
                    Pager { id: notebooksPager; visible: page === "drawings" && pages > 1; count: notebooks.length; per: card.per }
                    Pager { id: projectsPager; visible: page === "projects" && pages > 1; count: projectsPage.list.length; per: card.per }
                    Row {
                        anchors.right: parent.right; spacing: root.u
                        visible: page === "tablet"
                        Btn { visible: !sending && library.length > 0; label: library.length > 0 && library.every(function (d) { return picked[d.id]; }) ? "Clear" : "Select all"; onTapped: pickAll() }
                        Btn { visible: !sending; on: true; off: pickedCount === 0; pic: "upload"; label: pickedCount ? "Upload " + pickedCount : "Upload"; onTapped: ask(Object.keys(picked).map(function (id) { return picked[id]; })) }
                        Btn { visible: sending; off: stopping; label: stopping ? "Stopping..." : "Stop"; onTapped: stopping = true }
                    }
                }
            }
        }
    }

    // ================================================================ which project an upload goes to
    Rectangle {
        id: whereTo
        anchors.fill: parent
        visible: pending !== null && page !== "login"
        property string space: "personal"
        readonly property int per: Math.max(3, Math.floor((height - root.u * 36) / (root.u * 7.6)))
        // the open project comes first, the others in the website's order (sort() here does not keep it)
        function part(open) { return projects.filter(function (p) { return p.space_type === space && (project !== null && p.id === project.id) === open; }); }
        readonly property var list: part(true).concat(part(false))
        MouseArea { anchors.fill: parent }
        Item {
            anchors { fill: parent; margins: root.u * 4 }
            Label { text: "Send to which project?"; width: parent.width - root.u * 20; font { pixelSize: root.u * 3.4; bold: true } }
            Btn { anchors.right: parent.right; y: -root.u * 0.8; pic: "close"; label: "Cancel"; onTapped: pending = null }
            Label { y: root.u * 6; width: parent.width; color: root.dim; elide: Text.ElideMiddle; text: !pending ? "" : pending.length === 1 ? pending[0].name : pending.length + " items" }
            Spaces { y: root.u * 11; space: whereTo.space; onPicked: function (s) { whereTo.space = s; wherePager.idx = 0; } }
            Column {
                y: root.u * 20; width: parent.width
                Repeater {
                    model: whereTo.list.slice(wherePager.idx * whereTo.per, (wherePager.idx + 1) * whereTo.per)
                    delegate: Line {
                        pic: "folder-c"; title: modelData.name; more: "upload"; selected: project !== null && project.id === modelData.id
                        info: selected ? "open now, folder " + folderIn(modelData).slice(-24) : when(modelData.updated_at)
                        onTapped: send(pending || [], modelData)
                    }
                }
            }
            Empty { visible: whereTo.list.length === 0; title: "No projects here"; hint: "Create one at " + session.server + "." }
            Pager { id: wherePager; anchors.bottom: parent.bottom; count: whereTo.list.length; per: whereTo.per }
        }
    }

    // ================================================================ reader
    Rectangle {
        anchors.fill: parent
        visible: readerKind !== ""
        MouseArea { anchors.fill: parent }
        Btn { id: rb; x: root.u * 2; y: root.u * 2; pic: "left"; label: "Back"; onTapped: { readerKind = ""; picture.source = ""; readerPages = []; chosen = null; } }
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
        enter: keyboard === "email" ? "Next" : "Log in"
        onTyped: function (text) { root.typed(text); }
        onErase: root.erased()
        onAccepted: root.entered()
        onDismissed: keyboard = ""
    }
}
