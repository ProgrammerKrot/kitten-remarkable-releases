.pragma library
// The web app's own calls, with the same names, addresses and order. They go through device/sk-api.sh, which
// adds the token and keeps it away from this code.
//
// Every call ends in done(result, error): error is null or { status, message, signedOut, verify }.

const BASE = "http://127.0.0.1:8750/sk/";
const UPLOAD_FOLDER = "playground"; // where the web app puts files when no folder is open

function query(o) {
    return Object.keys(o).map(function (k) { return k + "=" + encodeURIComponent(o[k]); }).join("&");
}

function failure(status, text, login) {
    let detail = text, fields = {};
    try {
        const o = JSON.parse(text);
        detail = o.detail !== undefined ? o.detail : o.message;
        if (detail && typeof detail === "object") { fields = detail; detail = fields.message; }
    } catch (e) { /* plain text from the tablet's own service */ }
    detail = typeof detail === "string" ? detail.trim() : "";
    let message;
    if (status === 0) message = "The KittyCat service is not running.";
    else if (login && status === 401) message = "Email or password is incorrect.";
    else if (status === 401) message = "Please sign in again.";
    else if (login && status === 403 && fields.requires_verification === true) message = "Confirm your email first: sign in once on the website.";
    else if (status === 429) message = "Too many attempts. Please wait and try again.";
    else if (status === 403) message = detail || "You do not have access to this.";
    else if (status > 502 || status === 500) message = "SmartKitten is temporarily unavailable. Please try again.";
    else message = detail && detail.length < 240 && detail.charAt(0) !== "<" ? detail : "Something went wrong (" + status + ").";
    return { status: status, message: message, signedOut: !login && status === 401 };
}

function request(path, body, done, options) {
    const o = options || {}, x = new XMLHttpRequest();
    let over = false;
    x.onreadystatechange = function () {
        if (x.readyState !== 4 || over) return;
        over = true;
        if (x.status < 200 || x.status > 299) { done(null, failure(x.status, x.responseText, o.login)); return; }
        if (o.text) { done(x.responseText, null); return; }
        let value;
        try { value = JSON.parse(x.responseText); } catch (e) { value = null; }
        if (value === null || typeof value !== "object") done(null, { status: x.status, message: "Unexpected response. Please try again.", signedOut: false });
        else done(value, null);
    };
    x.open(body === null ? "GET" : "POST", BASE + path);
    if (body === null) x.send();
    else { x.setRequestHeader("Content-Type", o.type || "application/json"); x.send(typeof body === "string" ? body : JSON.stringify(body)); }
}

function call(path, body, done) { request("api?p=" + path, body, done); }

// ---- account
function getSession(done) { request("session", null, done); }
function login(identifier, password, remember, done) {
    const id = identifier.trim();
    request("login?remember=" + (remember ? 1 : 0), { identifier: id, username: id, password: password, remember_me: remember }, done, { login: true });
}
function logout(done) { request("logout", "{}", done); }
function getCurrentUser(done) { call("account/users/get-current", {}, done); }

// ---- projects and files
function findProjects(done) { call("project/find", { include_archived: false }, done); }
function listDocuments(projectId, done) { call("document/documents/list", { project_id: projectId }, done); }
function createDocumentFromAsset(data, done) { call("document/documents/create-from-file", data, done); }
function createDocumentVersion(data, done) { call("document/versions/create", data, done); }

function normalizePath(path) { return path.replace(/\\/g, "/").replace(/^\/+/, "").replace(/\/{2,}/g, "/"); }
function fileName(path) { const n = normalizePath(path).split("/").filter(Boolean); return n.length ? n[n.length - 1] : path; }
function extension(path) { const m = /\.([^.\/]+)$/.exec(path); return m ? m[1].toLowerCase() : ""; }
function fileKind(path) {
    const e = extension(path);
    if (e === "pdf") return "pdf";
    if (["md", "markdown", "txt"].indexOf(e) >= 0) return "note";
    if (["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "ico", "tif", "tiff"].indexOf(e) >= 0) return "image";
    return "file";
}
function hidden(path) { return fileName(path) === ".folder" || normalizePath(path).toLowerCase() === "links.tr"; }

function uniqueName(folder, name, documents) { // name.pdf, name (1).pdf, ...
    const taken = {};
    documents.forEach(function (d) { taken[normalizePath(d.title).toLowerCase()] = true; });
    const dot = name.lastIndexOf("."), stem = dot > 0 ? name.slice(0, dot) : name, ext = dot > 0 ? name.slice(dot) : "";
    let candidate = name;
    for (let i = 1; taken[normalizePath(folder + "/" + candidate).toLowerCase()]; i++) candidate = stem + " (" + i + ")" + ext;
    return candidate;
}

// libraryId = a document on this tablet, sent as PDF.
// documentId = an existing project file that becomes one version newer; otherwise a new file is made.
function storeProjectPdf(projectId, folder, name, libraryId, documentId, done) {
    listDocuments(projectId, function (list, error) {
        if (error) { done(null, error); return; }
        const existing = list.items.filter(function (d) { return d.id === documentId; })[0] || null;
        const where = folder || UPLOAD_FOLDER;
        const path = existing ? existing.title : normalizePath(where + "/" + uniqueName(where, name, list.items));
        request("upload?" + query({ project: projectId, name: fileName(path), doc: libraryId }), "", function (asset, error) {
            if (error) { done(null, error); return; }
            if (existing) createDocumentVersion({ document_id: existing.id, source_asset_id: asset.id, version_kind: "working", change_reason: "file_upload" },
                function (v, error) { done(error ? null : { id: existing.id, title: path, asset: asset.id }, error); });
            else createDocumentFromAsset({ asset_id: asset.id, document_type: "pdf", title: path },
                function (d, error) { done(error ? null : { id: d.id, title: path, asset: asset.id }, error); });
        });
    });
}

function readText(assetId, done) { request("file?" + query({ asset: assetId, to: "text" }), null, done, { text: true }); }
function imageUrl(assetId) { return BASE + "file?" + query({ asset: assetId, to: "image" }); }
// Puts a project file into this tablet's library: done(id of the new document)
function toLibrary(assetId, name, done) {
    library("", function (before, error) {
        if (error) { done(null, error); return; }
        const old = {};
        before.forEach(function (d) { old[d.id] = true; });
        request("file?" + query({ asset: assetId, to: "library", name: name }), null, function (ok, error) {
            if (error) { done(null, error); return; }
            (function look(tries) {
                library("", function (after, error) {
                    const added = (after || []).filter(function (d) { return !d.folder && !old[d.id]; });
                    const made = added.filter(function (d) { return d.name.replace(/\.(pdf|epub)$/i, "") === name.replace(/\.(pdf|epub)$/i, ""); })[0] || added[0];
                    if (made) done(made.id, null);
                    else if (tries > 1) look(tries - 1);
                    else done(null, error || { status: 0, message: name + " is in My files. Open it from there.", signedOut: false });
                });
            })(8);
        });
    });
}

// ---- this tablet
function getMyTablets(done) { call("remarkable/pdf/tablets/mine", "", done); }
function connectTablet(handle, done) { call("remarkable/pdf/tablets/connect", { handle: handle }, done); }
// The tablet's own library, from the reMarkable USB web interface (kcd.sh /docs).
function library(folderId, done) {
    request("../docs?id=" + folderId, null, function (list, error) {
        if (error) { done(null, error); return; }
        done(list.map(function (d) { return { id: d.ID, name: d.VissibleName || d.VisibleName || "Untitled", folder: d.Type === "CollectionType", type: d.fileType || "notebook" }; })
            .sort(function (a, b) { return a.folder !== b.folder ? (a.folder ? -1 : 1) : a.name.localeCompare(b.name); }), null);
    });
}
// Everything ticked, with folders opened up: done([{ id, name, dir }])
function collect(picked, done) {
    const out = [], queue = picked.slice();
    function next() {
        const item = queue.shift();
        if (!item) { done(out, null); return; }
        if (!item.folder) { out.push(item); next(); return; }
        library(item.id, function (list, error) {
            if (error) { done(null, error); return; }
            const dir = normalizePath(item.dir + "/" + cleanName(item.name));
            list.forEach(function (d) { queue.push({ id: d.id, name: d.name, folder: d.folder, dir: dir }); });
            next();
        });
    }
    next();
}
function cleanName(name) { return name.replace(/[\\/:*?"<>|\u0000-\u001f]+/g, " ").replace(/\s+/g, " ").trim().slice(0, 120) || "Untitled"; }
function pdfName(name) { return cleanName(name.replace(/\.(pdf|epub)$/i, "")) + ".pdf"; }

// what the app remembers between runs: the chosen project, what was written on here, which project file each tablet document became
// so sending a notebook again makes a new version of that file and not a second copy
function readState(done) { request("state", null, function (state) { done(state || {}); }); }
function saveState(state, done) { request("state", state, done || function () {}); }
