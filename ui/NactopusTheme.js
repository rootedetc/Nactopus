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

function localIconUrl(path) {
    var value = String(path || "")
    if (value === "" || value.indexOf("..") >= 0) return ""
    return /^file:\/\/\/[A-Za-z0-9._\/-]+\/packages\/[a-z][a-z0-9_]{0,63}\/payload\/[A-Za-z0-9._\/-]+\.png$/.test(value) ? value : ""
}

function isValidFingerprint(value) {
    return /^[0-9a-f]{64}$/.test(String(value || ""))
}

// Verification must come from a completed signature check reported by the
// daemon. Never derive it from an official flag, install policy or static hint.
function isVerifiedSource(source) {
    if (!source || typeof source !== "object") return false
    if (source.verified !== true) return false
    if (source.browse_only === true || source.unsigned === true || source.trusted_unsigned === true) return false
    if (source.signature_verified === false || source.key_changed === true) return false
    if (source.error_code === "key_changed" || source.error_code === "bad_signature") return false
    if (source.signature_status !== undefined && source.signature_status !== null) {
        var status = String(source.signature_status).toLowerCase()
        if (status !== "verified" && status !== "valid") return false
    }
    return true
}

// True for a signature/key failure that must stay visible even if a source
// was previously approved or the daemon reports an install policy flag.
function sourceHasSignatureFailure(source) {
    if (!source || typeof source !== "object") return false
    if (source.key_changed === true) return true
    if (source.error_code === "key_changed" || source.error_code === "bad_signature") return true
    if (source.signature_status !== undefined && source.signature_status !== null) {
        var status = String(source.signature_status).toLowerCase()
        if (status === "invalid" || status === "bad" || status === "failed" || status === "error") return true
    }
    if (source.signature_verified === false && source.verified === true) return true
    return false
}

function isTrustedUnsigned(source) {
    if (!source || typeof source !== "object") return false
    if (source.verified === true || isVerifiedSource(source)) return false
    return source.trusted_unsigned === true
}

// Respect the daemon's explicit install_allowed/trusted_unsigned booleans.
// Fall back only for older snapshots that predate those fields.
function isInstallAllowed(source) {
    if (!source || typeof source !== "object") return false
    if (typeof source.install_allowed === "boolean") return source.install_allowed
    if (sourceHasSignatureFailure(source)) return false
    if (source.trusted_unsigned === true) return true
    if (source.browse_only === true || source.unsigned === true) return false
    return source.verified === true
}

function pad2(value) {
    return value < 10 ? "0" + String(value) : String(value)
}

function formatUtcTimestamp(value) {
    if (value === null || value === undefined || value === "" || value === 0 || value === "0") return "Never"
    var ms
    if (typeof value === "number") {
        ms = value < 100000000000 ? value * 1000 : value
    } else {
        var raw = String(value).replace(/^\s+|\s+$/g, "")
        if (raw === "") return "Never"
        if (/^[0-9]+$/.test(raw)) {
            var n = Number(raw)
            ms = n < 100000000000 ? n * 1000 : n
        } else {
            ms = Date.parse(raw)
        }
    }
    if (isNaN(ms) || !isFinite(ms)) return ""
    var d = new Date(ms)
    if (isNaN(d.getTime())) return ""
    return d.getUTCFullYear() + "-" + pad2(d.getUTCMonth() + 1) + "-" + pad2(d.getUTCDate()) +
        " " + pad2(d.getUTCHours()) + ":" + pad2(d.getUTCMinutes()) + " UTC"
}

function sanitizeDetail(value) {
    var text = String(value === null || value === undefined ? "" : value)
    text = text.replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").replace(/^\s+|\s+$/g, "")
    if (text.length > 240) text = text.slice(0, 237) + "..."
    return text
}

function describeResult(result) {
    if (!result || typeof result !== "object") return "Request failed."
    var code = String(result.code || "").replace(/^\s+|\s+$/g, "").toLowerCase()
    var data = (result.data && typeof result.data === "object") ? result.data : {}
    var status = result.http_status
    if (status === undefined || status === null || status === "") status = data.http_status
    var detail = sanitizeDetail(result.message || result.error || data.detail || data.message || "")
    var retry = result.retry_after
    if (retry === undefined || retry === null || retry === "") retry = data.retry_after
    if (!code) return detail || "Request failed."
    var advice = ""
    if (code === "invalid_input") advice = "Invalid source address. Use owner/repo or an HTTPS GitHub repository URL."
    else if (code === "offline") advice = "Offline. Connect Wi-Fi or a hotspot, then try again."
    else if (code === "timeout") advice = "The request timed out. Try again."
    else if (code === "tls") advice = "Secure connection failed (TLS). Check the network and head-unit clock, then try again."
    else if (code === "not_found") advice = "Source not found. Check that the publisher published nactopus.json in the latest release, or enter an explicit catalog URL."
    else if (code === "rate_limited") advice = "Rate limited by the server. Wait and try again."
    else if (code === "http") advice = "Server returned an HTTP error."
    else if (code === "too_large") advice = "The source response is too large. Ask the publisher to reduce the catalog."
    else if (code === "invalid_catalog") advice = "The catalog is not valid Nactopus v1 JSON."
    else if (code === "unsigned") advice = "The catalog is unsigned. It can stay browse-only, or you can approve the unsigned third-party source only after a plain-language confirmation that its packages can run privileged code; provide the publisher's PEM public key to verify its signature."
    else if (code === "key_changed") advice = "This source’s identity has changed. Updates are paused. Check with the source publisher before adding it again."
    else if (code === "bad_signature") advice = "Signature verification failed. The catalog was not accepted."
    else if (code === "confirmation_required") advice = "Confirmation required before this change can be applied."
    else if (code === "stale_plan") advice = "The plan is stale because packages, sources or pins changed. Review a fresh plan before applying."
    else if (code === "expired_token" || code === "invalid_token" || code === "stale_preview") advice = "The preview expired or changed. Preview the source again before adding it."
    else if (code === "fingerprint_mismatch") advice = "The source changed while it was being added. Preview it again."
    else if (code === "busy") advice = "Another operation is in progress. Wait for it to finish, then try again."
    else advice = detail || ("Request failed (" + code + ").")
    var out = advice
    if (status !== undefined && status !== null && status !== "") {
        if (code !== "http") out += " (HTTP " + String(status) + ")"
        else out = "Server returned HTTP " + String(status) + "."
    } else if (detail && code === "http") {
        out += " " + detail
    }
    if (code === "rate_limited" && retry !== undefined && retry !== null && retry !== "") {
        out += " Retry after " + String(retry) + " seconds."
    }
    if (detail && advice !== detail && code !== "http" && code !== "confirmation_required" && code !== "stale_plan" && code !== "key_changed" && code !== "fingerprint_mismatch") {
        out += " " + detail
    } else if (detail && (code === "confirmation_required" || code === "stale_plan")) {
        out = detail
    }
    return out
}

function sourceStatusText(row) {
    if (!row) return "Never"
    if (row.enabled === false) return "Disabled"
    if (row.stale === true) return "Stale"
    if (row.error_code || row.error) return "Error"
    return row.status ? String(row.status) : "Never"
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
