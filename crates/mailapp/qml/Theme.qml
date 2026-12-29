pragma Singleton

import QtQuick

// Design tokens — the single source of truth for colour, spacing, radius and
// type. Every pane reads these instead of hardcoding values, which is what
// keeps the app looking like one product (flaw F6).
//
// Why tokens rather than the platform palette: Qt Quick Controls' native
// Windows style ignores most customisation and looks nothing like the Linux
// build, so `main.rs` pins the Basic style and we paint everything ourselves.
// Identical rendering on Omarchy and Windows is the point.
QtObject {
    id: theme

    // Platform palette (QGuiApplication::palette, unaffected by Main.qml's
    // per-window palette override): used when the platform theme leaves
    // Application.styleHints.colorScheme as Qt.Unknown (e.g. qtengine).
    readonly property SystemPalette systemPalette: SystemPalette {
        colorGroup: SystemPalette.Active
    }

    // Desktop light/dark preference: honour Qt's colorScheme when reported,
    // else fall back to whether the platform window colour is darker than
    // its text colour.
    readonly property bool systemDark: Application.styleHints.colorScheme === Qt.Unknown
                                       ? systemPalette.window.hslLightness < systemPalette.windowText.hslLightness :
                                         Application.styleHints.colorScheme === Qt.Dark

    // Active mode; Main.qml binds this through SettingsBridge so the
    // Interface Theme preference applies live on Save. Defaults to
    // `systemDark` for standalone QML tests without a bridge.
    property bool dark: systemDark

    // Interface scale (Settings → Interface). Qt already applies the
    // compositor scale; this multiplies on top for users who want the app
    // itself larger (desktop text-size settings don't reach Qt). Type,
    // text-bearing heights and fixed control boxes scale — spacing, radii
    // and dialog widths stay put. The Qt settings feed supplies the steps.
    property real uiScale: 1.0
    // Keep the original pane proportions through 150%, then make room for larger type.
    readonly property real paneScale: Math.max(1, uiScale / 1.5)

    // Share spare three-pane width; keep most of it for the reading pane.
    function folderPaneWidth(available: real): int {
        const extra = Math.max(0, available - 1100 * paneScale);
        return Math.round(Math.min(350 * paneScale, 250 * paneScale + extra * 0.08));
    }
    function messagePaneWidth(available: real): int {
        const extra = Math.max(0, available - 1100 * paneScale);
        return Math.round(Math.min(660 * paneScale, 360 * paneScale + extra * 0.20));
    }

    // --- surfaces ---------------------------------------------------------
    readonly property color bg: dark ? "#16181d" : "#ffffff"
    readonly property color bgAlt: dark ? "#1b1e24" : "#f7f8fa"
    readonly property color bgRaised: dark ? "#22262d" : "#ffffff"
    readonly property color border: dark ? "#2c323b" : "#e3e6ea"
    readonly property color hover: dark ? "#232830" : "#f1f3f6"
    readonly property color selected: dark ? "#25314a" : "#e7efff"

    // --- content ----------------------------------------------------------
    readonly property color text: dark ? "#e6e8eb" : "#1c1f23"
    readonly property color textMuted: dark ? "#98a1ad" : "#6b7280"
    readonly property color accent: dark ? "#5c93ff" : "#2f6fed"
    readonly property color accentText: "#ffffff"
    readonly property color star: "#f0a92c"
    readonly property color danger: dark ? "#f2777a" : "#c8342f"
    readonly property color warning: dark ? "#f0b35a" : "#9a5b00"
    readonly property color success: dark ? "#6cc88f" : "#1e7a3c"

    // --- metrics ----------------------------------------------------------
    readonly property int xs: 4
    readonly property int sm: 8
    readonly property int md: 12
    readonly property int lg: 16
    readonly property int xl: 24

    readonly property int radius: 6
    readonly property int radiusLg: 10

    readonly property int rowHeight: Math.round(34 * uiScale)
    readonly property int listItemHeight: Math.round(78 * uiScale)
    readonly property int toolbarHeight: Math.round(48 * uiScale)

    // Fixed control boxes holding scaled text (buttons, inputs, combos,
    // icon buttons, checkboxes, pills). Everything text-bearing must read
    // one of these instead of a literal to avoid clipping.
    readonly property int controlHeight: Math.round(32 * uiScale)
    readonly property int miniButton: Math.round(24 * uiScale)
    readonly property int checkSize: Math.round(18 * uiScale)
    readonly property int pillHeight: Math.round(20 * uiScale)

    // --- type -------------------------------------------------------------
    readonly property int fontTiny: Math.round(11 * uiScale)
    readonly property int fontSmall: Math.round(12 * uiScale)
    readonly property int fontBase: baseFontAt(uiScale)
    function baseFontAt(scale: real): int {
        return Math.round(13 * scale);
    }
    readonly property int fontMedium: Math.round(15 * uiScale)
    readonly property int fontTitle: Math.round(20 * uiScale)

    // Scale sender-defined px/pt sizes too. The QML header and its spacer
    // already use window pixels, so keep the spacer at its original height.
    function readerCss(zoom: real): string {
        return webScrollbarCss() + "body{zoom:" + zoom + "}#mc-top{zoom:" + (1 / zoom) + "}";
    }

    // Scrollbars inside WebEngine pages (reader, composer editor) are app
    // chrome, not content: thin and in the app's colours (as the QML
    // ScrollBars: border handle, muted on hover) in every paint mode. Chromium honours the standard properties and then ignores
    // the ::-webkit ones, which remain for older engines.
    function webScrollbarCss() {
        var handle = theme.border.toString();
        var active = theme.textMuted.toString();
        return "html{scrollbar-width:thin;scrollbar-color:" + handle + " transparent}"
                + "::-webkit-scrollbar{width:8px;height:8px;background:transparent}"
                + "::-webkit-scrollbar-thumb{background:" + handle + ";border-radius:4px}"
                + "::-webkit-scrollbar-thumb:hover{background:" + active + "}"
                + "::-webkit-scrollbar-corner{background:transparent}";
    }
}
