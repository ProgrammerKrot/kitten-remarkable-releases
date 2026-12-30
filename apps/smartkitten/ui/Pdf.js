.pragma library
// A drawing as a vector PDF: plain ASCII, so it can go out as an ordinary request body. The web app
// opens it on the board like any other PDF, and the lines stay sharp at any zoom.
//
// Page = { strokes: [{ tool, color, points: [x, y, width, x, y, width, ...] }] } in sheet units.

function num(n) { return String(Math.round(n * 100) / 100); }

function rgb(color) {
    const c = String(color);
    return [1, 3, 5].map(function (i) { return num(parseInt(c.substr(i, 2), 16) / 255); }).join(" ");
}

function hexText(s) { // UTF-16, so any language works in the title
    let out = "FEFF";
    for (let i = 0; i < s.length; i++) out += ("000" + s.charCodeAt(i).toString(16)).slice(-4).toUpperCase();
    return "<" + out + ">";
}

function strokeOps(s) {
    const p = s.points;
    const out = [(s.tool === "marker" ? "/M gs " : "/N gs ") + rgb(s.color) + " RG"];
    if (p.length === 3) { // a dot
        out.push(num(p[2]) + " w " + num(p[0]) + " " + num(p[1]) + " m " + num(p[0] + 0.01) + " " + num(p[1]) + " l S");
        return out.join("\n");
    }
    let width = -1, open = false;
    for (let i = 3; i < p.length; i += 3) {
        const w = Math.round((p[i - 1] + p[i + 2]) * 2) / 4;
        if (w !== width) {
            if (open) out.push("S");
            out.push(num(Math.max(w, 0.25)) + " w " + num(p[i - 3]) + " " + num(p[i - 2]) + " m");
            width = w; open = true;
        }
        out.push(num(p[i]) + " " + num(p[i + 1]) + " l");
    }
    out.push("S");
    return out.join("\n");
}

function make(title, pages, sheetWidth, sheetHeight) {
    const W = 600, H = Math.round(W * sheetHeight / sheetWidth), k = W / sheetWidth;
    const objects = ["<< /Type /Catalog /Pages 2 0 R >>", ""];
    const kids = [];
    pages.forEach(function (page) {
        const marks = page.strokes.filter(function (s) { return s.tool === "marker"; });
        const lines = page.strokes.filter(function (s) { return s.tool !== "marker"; });
        const ops = "1 J 1 j " + num(k) + " 0 0 -" + num(k) + " 0 " + H + " cm\n"
            + marks.concat(lines).map(strokeOps).join("\n") + "\n";
        const at = objects.length + 1;
        kids.push(at + " 0 R");
        objects.push("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 " + W + " " + H + "] /Contents " + (at + 1)
            + " 0 R /Resources << /ExtGState << /N << /BM /Normal >> /M << /BM /Darken >> >> >> >>");
        objects.push("<< /Length " + ops.length + " >>\nstream\n" + ops + "endstream");
    });
    objects[1] = "<< /Type /Pages /Count " + pages.length + " /Kids [" + kids.join(" ") + "] >>";
    objects.push("<< /Title " + hexText(title) + " /Producer (SmartKitten for reMarkable) >>");

    const parts = ["%PDF-1.4\n"];
    let length = parts[0].length;
    const xref = objects.map(function (o, i) {
        const at = length, text = (i + 1) + " 0 obj\n" + o + "\nendobj\n";
        parts.push(text); length += text.length;
        return ("000000000" + at).slice(-10) + " 00000 n \n";
    });
    parts.push("xref\n0 " + (objects.length + 1) + "\n0000000000 65535 f \n" + xref.join("")
        + "trailer\n<< /Size " + (objects.length + 1) + " /Root 1 0 R /Info " + objects.length + " 0 R >>\nstartxref\n"
        + length + "\n%%EOF\n");
    return parts.join("");
}
