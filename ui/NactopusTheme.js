.pragma library

var colors = { background: "#000000", text: "#FFFFFF", info: "#A8B5C2", accent: "#2EA8E6", warning: "#F59E0B" }
var typography = { title: 48, row: 34, body: 32, caption: 24 }
var spacing = { margin: 24, rowHeight: 108, touchMin: 50 }

function color(styleObj, prop, fallback) {
    return ambiance(styleObj, prop, fallback)
}

function categoryColor(category) {
    return category ? colors.accent : colors.info
}

function categoryBg(category) {
    return colors.background
}

function cachedMedia(mediaCache, url) {
    var path = String((mediaCache && mediaCache[url]) || "")
    return /^file:\/\/\/tmp\/nactopus\/img\/[a-zA-Z0-9_.-]+$/.test(path) ? path : ""
}

function px(value, u) {
    return Math.round(value * (u || 1))
}

// Safely read a Style.ambiance property with a fallback token
function ambiance(styleObj, prop, fallback) {
    try {
        if (styleObj && styleObj.ambiance && styleObj.ambiance[prop] !== undefined)
            return styleObj.ambiance[prop]
    } catch (e) {}
    return fallback
}

// Convert string, array of strings, or array/object of { version, notes } to plain text.
function formatChangelog(changelog) {
    if (!changelog) return ""
    var lines = []
    function pushEntry(entry) {
        if (entry === null || entry === undefined) return
        if (typeof entry === "string") {
            var s = entry.replace(/^\s+|\s+$/g, "")
            if (s !== "") lines.push(s)
            return
        }
        if (typeof entry === "object") {
            var header = ""
            if (entry.version) {
                var v = String(entry.version).replace(/^\s+|\s+$/g, "")
                header = (v.indexOf("v") === 0 || v.indexOf("V") === 0) ? v : ("v" + v)
            }
            var notes = entry.notes
            if (notes === undefined || notes === null) notes = entry.changes
            if (notes === undefined || notes === null) notes = entry.summary
            if (notes && notes.length !== undefined && typeof notes !== "string") {
                if (header !== "") lines.push(header)
                for (var j = 0; j < notes.length; j++) {
                    var item = String(notes[j] || "").replace(/^\s+|\s+$/g, "")
                    if (item !== "") lines.push((item.indexOf("-") === 0 || item.indexOf("*") === 0) ? item : ("- " + item))
                }
            } else {
                var body = notes ? String(notes).replace(/^\s+|\s+$/g, "") : ""
                if (header !== "" && body !== "") {
                    if (body.indexOf("\n") >= 0) lines.push(header + "\n" + body)
                    else lines.push(header + ": " + body)
                } else if (header !== "") {
                    lines.push(header)
                } else if (body !== "") {
                    lines.push(body)
                }
            }
        }
    }
    if (typeof changelog === "string") {
        return changelog.replace(/^\s+|\s+$/g, "")
    }
    if (changelog.length !== undefined && typeof changelog.length === "number") {
        for (var i = 0; i < changelog.length; i++) {
            var raw = changelog[i]
            if (typeof raw === "string") {
                var trimmed = raw.replace(/^\s+|\s+$/g, "")
                if (trimmed !== "") {
                    lines.push((trimmed.indexOf("-") === 0 || trimmed.indexOf("*") === 0) ? trimmed : ("- " + trimmed))
                }
            } else {
                pushEntry(raw)
            }
        }
        return lines.join("\n")
    }
    pushEntry(changelog)
    return lines.join("\n")
}
