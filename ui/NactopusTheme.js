.pragma library

// Native PSA NAC Wave 3/4 design tokens for Nactopus.
// Designed to blend seamlessly with UiKit's Style.ambiance dark chrome
// while adding a subtle octopus teal-blue accent for Nactopus identity.

var colors = {
    // Base surfaces (dark NAC chrome)
    bgBase: "#0C1016",
    bgSidebar: "#111720",
    bgSurface: "#161E29",
    bgSurfaceElevated: "#1D2735",
    bgSurfacePressed: "#243245",
    bgModalScrim: "#CC090D12",

    // Borders & hairlines
    borderSubtle: "#253142",
    borderStrong: "#35465E",
    divider: "#1E2836",

    // Nactopus accent (subtle oceanic teal-blue)
    accent: "#1FB6C9",
    accentSoft: "#1A3945",
    accentPressed: "#1694A6",
    accentGlow: "#331FB6C9",

    // Semantic states (aligned with NAC ambiance)
    textPrimary: "#F2F6FA",
    textSecondary: "#9AA8BA",
    textMuted: "#68778C",
    success: "#32C48D",
    successSoft: "#16382E",
    warning: "#F59E0B",
    warningSoft: "#3B2A12",
    danger: "#EF4444",
    dangerSoft: "#3D181C",
    info: "#38BDF8",
    infoSoft: "#153247"
}

var typography = {
    // Fallback family when Style.ambiance.global_header_font_family is unavailable
    fontFamily: "Peugeot",
    h1: 36,
    h2: 28,
    h3: 24,
    body: 21,
    caption: 17,
    badge: 15
}

var spacing = {
    xs: 6,
    sm: 12,
    md: 18,
    lg: 24,
    xl: 32,
    sidebarWidth: 210,
    touchMin: 68,       // Minimum automotive touch target (px at u=1)
    rowHeight: 104,     // Matches NAC SettingsLine (108 * u)
    cardHeight: 196,
    cardRadius: 10,
    buttonRadius: 8,
    badgeRadius: 6
}

// Helper to scale a token value by the NAC layout unit `u`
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

// Badge color lookup for package categories
function categoryColor(category) {
    var c = (category || "").toLowerCase()
    if (c === "camera" || c === "video") return colors.info
    if (c === "audio" || c === "interface" || c === "theme" || c === "ui") return colors.accent
    if (c === "utility" || c === "system" || c === "kernel" || c === "rescue") return colors.warning
    if (c === "app" || c === "telemetry" || c === "can") return colors.success
    return colors.textSecondary
}

function categoryBg(category) {
    var c = (category || "").toLowerCase()
    if (c === "camera" || c === "video") return colors.infoSoft
    if (c === "audio" || c === "interface" || c === "theme" || c === "ui") return colors.accentSoft
    if (c === "utility" || c === "system" || c === "kernel" || c === "rescue") return colors.warningSoft
    if (c === "app" || c === "telemetry" || c === "can") return colors.successSoft
    return colors.bgSurfaceElevated
}
