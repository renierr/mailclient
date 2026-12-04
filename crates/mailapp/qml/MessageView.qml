import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine
import QtQuick.Dialogs
import QtCore

import Mailclient
import "components"

// Reader pane. `message` roles come from the Rust feed:
// {subject, from, reply_to, date, body_text, body_html, is_html, has_remote_images}.
// Sender display name + To/Cc/full date come from the on-demand headers
// (`message_headers_json`), loaded once per opened message — the feed only
// carries the bare From address.
// - Plain mail renders as PlainText (never shows HTML source as code).
// - HTML was sanitized in Rust (scripts/handlers/styles stripped).
//   Inline `cid:`/`data:` images are part of the mail and always shown;
//   remote `http(s)` images are stripped unless the setting allows them or
//   the user taps "Show once" (re-sanitized on demand via `backend`).
// - WebEngine runs with JS/plugins off. `autoLoadImages` stays on so inline
//   images render; remote blocking is done by the sanitizer (which removed
//   the URLs) plus `localContentCanAccessRemoteUrls` (defense in depth).
Rectangle {
    id: root

    property var message
    property bool loadRemoteImages: false
    // URL currently under the mouse in the HTML body (via WebEngineView's
    // linkHovered signal; "" when hovering nothing). Drives the statusline
    // and the custom link context menu.
    property string hoveredLinkUrl: ""
    // "small" | "normal" (default) | "large": plain-text body size, bound to
    // the `reader_font_size` setting via Main. HTML mail takes it as the
    // document's base size; sizes a mail sets itself stay its own.
    property string readerFont: "normal"
    // What a link click does: `examine` (default, safety dialog first) or
    // `browser` (open directly). Bound to the `link_click_action` setting
    // via Main.
    property string linkClickAction: "examine"
    // Rust Bridge, for the on-demand "Show once" re-sanitize. Set by Main.
    property var backend
    // Where `message` lives (Main binds the shown folder): every bridge call
    // about it names this folder.
    property int accountId: -1
    property int folderId: -1
    property string folderPath: ""
    property string remoteHtml: ""
    signal replyRequested
    signal replyAllRequested
    signal forwardRequested
    // "Edit & resend" on a bounce's delivery report card.
    signal resendRequested
    // A report card's "Open sent mail": the original by folder path and uid.
    signal openOriginalRequested(string path, int uid)
    signal starRequested
    signal archiveRequested
    signal moveRequested
    signal deleteRequested
    signal purgeRequested
    signal findSimilarRequested
    signal statusMessage(string text)
    signal errorMessage(string title, string detail)

    color: Theme.bg

    // Derived, decided in Rust — no QML `<`/`>` guessing.
    readonly property bool isHtml: message !== undefined && message.is_html === true
    readonly property string plainBody: message ? (message.body_text !== undefined ? message.body_text : (message.body
                                                                                                          || "")) : ""
    readonly property string htmlBody: message ? (message.body_html !== undefined ? message.body_html : "") : ""
    readonly property bool hasRemote: message !== undefined && message.has_remote_images === true
    property bool allowRemoteOnce: false
    // A designed mail (own colours) in a dark theme is darkened as a whole;
    // this per-message toggle shows it as sent. Mail without colours just
    // takes the theme. Decided by mailcore (`html::reader::paint_for`).
    readonly property bool htmlColored: message !== undefined && message !== null && message.html_colored === true
    property bool originalColors: false
    readonly property string paintMode: root.backend ? root.backend.reader_paint(root.htmlColored, Theme.dark,
                                                                                 root.originalColors) : "theme"
    // The body as loaded: the one-shot remote copy, else the feed's.
    readonly property string shownHtml: root.remoteHtml !== "" ? root.remoteHtml : root.htmlBody
    // Fixed-width newsletters are loosened below this page width (0: the
    // mail has none); shown as sent, they keep their design.
    readonly property int fitBelow: root.isHtml && root.backend ? root.backend.reader_fit_below(root.shownHtml) : 0
    readonly property bool fitLayout: !root.originalColors && root.fitBelow > 0 && bodyLoader.width > 0
                                      && bodyLoader.width < root.fitBelow
    property bool isFullscreen: false
    signal fullscreenRequested
    // Narrower layouts give the reader the whole content area; the chevron
    // back is how the user returns to the list. Set by Main.
    property bool showBack: false
    signal backRequested

    // Keyed on the UID, not on `message` itself: the feed is re-parsed after
    // every open, star, delete and sync, so `message` is a fresh object each
    // time even when it is the same mail. Reloading WebEngine on object
    // identity meant tearing the document down and back up on every click.
    readonly property int messageUid: message !== undefined && message !== null ? message.uid : -1

    onMessageUidChanged: {
        // One-shot remote consent is per-message.
        root.allowRemoteOnce = false;
        root.originalColors = false;
        root.remoteHtml = "";
        root.headerExpanded = false;
        root.hoveredLinkUrl = "";
        plainFlick.contentY = 0;
        plainText.deselect();
        root.loadHeaders();
        root.reloadHtml();
    }
    onHtmlBodyChanged: {
        // A fresh feed (sync, settings toggle) invalidates the one-shot copy.
        if (!root.allowRemoteOnce)
            root.remoteHtml = "";
        root.reloadHtml();
    }
    onRemoteHtmlChanged: root.reloadHtml()
    onLoadRemoteImagesChanged: root.reloadHtml()
    onAllowRemoteOnceChanged: root.reloadHtml()
    onPaintModeChanged: root.reloadHtml()
    onFitLayoutChanged: root.reloadHtml()
    onReaderFontChanged: root.reloadHtml()

    // Uncolored HTML mails keep paintMode === "theme" in both modes, so
    // flipping light/dark still needs a reload for the new sheet colours.
    Connections {
        target: Theme
        function onDarkChanged() {
            root.reloadHtml();
        }
    }

    // Coalesced: opening another mail changes several of the inputs above in
    // one go (uid, remote copy, consent, colours, body), and each used to
    // rebuild the page. `Qt.callLater` runs `loadShownHtml` once per event
    // loop turn, however many of them fired.
    function reloadHtml() {
        Qt.callLater(root.loadShownHtml);
    }

    function loadShownHtml() {
        if (root.isHtml && bodyLoader.item)
            bodyLoader.item.loadHtml(root.wrapDoc(root.shownHtml), "");
    }

    function showRemoteOnce() {
        if (!root.message || root.message.uid === undefined)
            return;
        // The feed stripped remote URLs (setting off), so re-sanitize the
        // stored raw body with remotes kept for this view only.
        var html = "";
        if (root.backend && root.backend.message_html)
            html = root.backend.message_html(root.folderId, root.message.uid, true);
        if (html !== "")
            root.remoteHtml = html;
        root.allowRemoteOnce = true;
        root.statusMessage(qsTr("Remote images allowed for this message only"));
    }

    function effectiveAutoLoad() {
        return root.loadRemoteImages || root.allowRemoteOnce;
    }

    // Non-inline files from the Rust feed (bytes stay in SQLite until saved).
    // A file an event or contact card already opens and saves (`in_card`)
    // is left out, so one file never stacks two cards in the header.
    readonly property var fileAttachments: {
        if (root.message === undefined || root.message === null || root.message.attachments === undefined)
            return [];
        var out = [];
        for (var i = 0; i < root.message.attachments.length; i++) {
            if (root.message.attachments[i].is_inline === true)
                continue;
            if (root.message.attachments[i].in_card === true)
                continue;
            out.push(root.message.attachments[i]);
        }
        return out;
    }

    // Names come from the core: `display_name` to show, `file_name` for
    // anything written (mailcore::paths::safe_attachment_name), and
    // `size_text` for the byte count (mailcore::maintenance::format_bytes).
    function displayName(a) {
        return a.display_name || a.filename || "";
    }

    // Copy to the system clipboard. QML has no Clipboard singleton, so this
    // goes through a hidden TextEdit (selectAll + copy, no new dependencies).
    function copyText(s) {
        clipboardHelper.text = s;
        clipboardHelper.selectAll();
        clipboardHelper.copy();
        clipboardHelper.clear();
    }

    // One place deciding what a clicked link does (left, middle and
    // Ctrl+click all land here). Whether a link may leave the app at all is
    // mailcore's (`html::link_info`, the sanitizer's own rule); the setting
    // arrives normalized. Only the side effects stay here.
    function linkInfo(url) {
        return root.backend ? FeedJson.parse(root.backend.link_info_json(url || ""), ({})) : ({});
    }

    function handleLinkUrl(url) {
        if (root.linkInfo(url).safe !== true)
            return;
        if (root.linkClickAction === "browser") {
            Qt.openUrlExternally(url);
            root.statusMessage(qsTr("Opened in browser"));
        } else {
            root.openExamineDialog(url);
        }
    }

    // Open the examine dialog for a clicked or right-clicked link. One
    // function (not inline in the WebEngineView) so exactly one place
    // touches the dialog.
    function openExamineDialog(url) {
        examineLinkDialog.url = url;
        examineLinkDialog.open();
    }

    function saveOne(a) {
        if (!root.backend || !root.backend.save_attachment)
            return;
        saveOneDialog.attachmentId = a.id;
        var base = StandardPaths.writableLocation(StandardPaths.DownloadLocation);
        saveOneDialog.selectedFile = root.backend.file_url_in(base.toString(), a.file_name || "");
        saveOneDialog.open();
    }

    function saveAll() {
        if (!root.backend || !root.backend.save_all_attachments)
            return;
        var base = StandardPaths.writableLocation(StandardPaths.DownloadLocation);
        if (base.toString() !== "")
            saveAllDialog.selectedFolder = root.backend.file_url_in(base.toString(), "");
        saveAllDialog.open();
    }

    // Inline images sync never kept: fetch them from the server on request.
    // The finished job reloads the feed, and the body comes back with them.
    // Also fills a contact card whose `.vcf` is not cached (`note` says so).
    function downloadInline(note) {
        if (!root.backend || !root.message)
            return;
        root.statusMessage(note || qsTr("Downloading images…"));
        var r = root.backend.download_inline_images(root.folderId, root.message.uid);
        if (r !== "")
            root.statusMessage(r);
    }

    // Open in the system viewer — downloads first when not cached yet.
    function openOne(a) {
        if (!root.backend || !root.backend.open_attachment)
            return;
        root.statusMessage(qsTr("Opening…"));
        var url = root.backend.open_attachment(a.id);
        if (url !== "")
            root.errorMessage(qsTr("Could not open attachment"), url);
    }

    // Full headers for the opened mail (sender display name, To/Cc, full
    // date) — same on-demand source as the Headers dialog, loaded once per
    // message so the header shows more than the bare From address.
    function loadHeaders() {
        root.headersInfo = ({});
        if (!root.backend || !root.backend.message_headers_json || root.messageUid < 0)
            return;
        root.headersInfo = FeedJson.parse(root.backend.message_headers_json(root.folderId, root.messageUid), ({}));
    }

    // Sender parts and the Reply-To decision come parsed from the reader
    // payload (mailcore feed::message_json), shared with Flutter.
    readonly property var sender: ({
                                       "name": root.message ? (root.message.from_name || root.message.from || "") : "",
                                       "addr": root.message ? (root.message.from || "") : ""
                                   })
    readonly property string replyToAddr: root.message ? (root.message.reply_to || "") : ""
    readonly property bool replyToDiffers: !!root.message && root.message.reply_to_differs === true
    readonly property string toLine: root.joinAddrs(root.headersInfo.to)
    readonly property string ccLine: root.joinAddrs(root.headersInfo.cc)
    readonly property string fullDate: (root.headersInfo.date || "") !== "" ? root.headersInfo.date : (root.message
                                                                                                       ? root.message.date :
                                                                                                         "")

    // Collapsible extra header info. Auto-collapses on narrow panes so the
    // body keeps its space; the chevron re-opens it on demand.
    property bool headerExpanded: false
    onWidthChanged: {
        if (root.width < Math.round(480 * Theme.uiScale))
            root.headerExpanded = false;
    }

    // Header details for the Headers dialog (Roundcube-style "Kopfzeilen"):
    // fetched on demand, never part of the feed rows. Also feeds the
    // sender/recipient lines above (loaded once per opened message).
    property var headersInfo: ({})

    function joinAddrs(v) {
        if (v === undefined || v === null)
            return "";
        if (typeof v === "string")
            return v;
        if (v.length === undefined)
            return "";
        var out = [];
        for (var i = 0; i < v.length; i++)
            out.push(v[i]);
        return out.join(", ");
    }

    function openHeaders() {
        root.loadHeaders();
        headersDialog.open();
    }

    // The theme colours a reader page is built from (`#rrggbb`).
    function themeColors() {
        return {
            "paper": Theme.bg.toString(),
            "ink": Theme.text.toString(),
            "link": Theme.accent.toString(),
            "quote": Theme.textMuted.toString(),
            "rule": Theme.border.toString()
        };
    }

    // Behind the document, so nothing flashes a different colour first.
    readonly property color docBackground: {
        var p = root.backend ? FeedJson.parse(root.backend.reader_palette_json(root.paintMode, JSON.stringify(
                                                                                   root.themeColors())), ({})) : ({});
        return p.paper || Theme.bg;
    }

    // The document around the sanitized body is mailcore's
    // (`html::reader::document`: CSP, base CSS, dark rewrite, width fitting),
    // the same one the Flutter reader shows. Only the scrollbar styling and
    // the header spacer's height are Qt's.
    function wrapDoc(inner) {
        if (!root.backend)
            return "";
        return root.backend.reader_document(inner, JSON.stringify({
                                                                      "paint": root.paintMode,
                                                                      "theme": root.themeColors(),
                                                                      // Room for the header block, which overlays the
                                                                      // top of the page and scrolls with it (see
                                                                      // `syncSpacer`).
                                                                      "top_space": Math.ceil(headerBlock.height),
                                                                      "allow_remote": root.effectiveAutoLoad(),
                                                                      // Reader text size on top of the interface scale.
                                                                      "scale": Theme.uiScale
                                                                               * root.backend.reader_text_scale(
                                                                                   root.readerFont),
                                                                      "fit": root.fitLayout,
                                                                      "extra_css": Theme.webScrollbarCss()
                                                                  }));
    }

    // Typed handle on the loaded HTML body (the Loader's `item` is a plain
    // QObject to the tooling).
    readonly property WebEngineView webView: bodyLoader.item as WebEngineView
    // Where the body is scrolled to. The header block follows it, so the
    // whole pane reads as one scrolling page.
    readonly property real contentScrollY: root.isHtml ? (root.webView ? root.webView.scrollPosition.y : 0) :
                                                         plainFlick.contentY
    // The header overlay stops short of the body's own scrollbar.
    readonly property int scrollGutter: 12

    // Keep the document's top spacer as tall as the header block above it.
    // ApplicationWorld: `javascriptEnabled` only governs the mail's own
    // (main-world) scripts, and the mail has none — the sanitizer strips them.
    function syncSpacer() {
        if (!root.isHtml || !root.webView)
            return;
        root.webView.runJavaScript("var e=document.getElementById('mc-top');if(e)e.style.height='" + Math.ceil(
                                       headerBlock.height) + "px';", WebEngineScript.ApplicationWorld);
    }

    // --- content ------------------------------------------------------------
    // One scrolling page: the header and attachments sit in an overlay that
    // moves with the body's scroll position, and the body reserves their
    // height at its top (plain: a y offset; HTML: a spacer in the document).
    // The body keeps its own scroller, so a long newsletter never becomes one
    // giant WebEngine surface.
    Item {
        anchors.fill: parent
        visible: root.message !== undefined
        clip: true

        // --- body: plain -----------------------------------------------
        Flickable {
            id: plainFlick
            anchors.fill: parent
            visible: !root.isHtml
            contentWidth: width
            contentHeight: headerBlock.height + plainText.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            // Mouse drag selects text instead of flick-panning the page;
            // wheel, touchpad and the scrollbar handle scrolling.
            interactive: false
            ScrollBar.vertical: ScrollBar {
                policy: ScrollBar.AsNeeded
            }

            function scrollPlainBy(dy) {
                var maxY = Math.max(0, plainFlick.contentHeight - plainFlick.height);
                plainFlick.contentY = Math.max(0, Math.min(maxY, plainFlick.contentY + dy));
            }

            ScrollWheel {}

            // Auto-scroll while drag-selecting past the top or bottom edge of
            // the viewport, extending the selection continuously.
            Timer {
                id: plainAutoScroll
                interval: 16
                repeat: true
                running: plainDragObserver.active && !root.isHtml
                onTriggered: {
                    // Ignore plain clicks/double-clicks near the edges until the
                    // pointer actually drags.
                    var tr = plainDragObserver.translation;
                    if (Math.abs(tr.x) < 4 && Math.abs(tr.y) < 4 && plainText.selectedText.length === 0)
                        return;
                    var scene = plainDragObserver.point.scenePosition;
                    var vp = plainFlick.mapFromItem(null, scene.x, scene.y);
                    var edge = Math.round(28 * Theme.uiScale);
                    var dy = 0;
                    if (vp.y > plainFlick.height - edge)
                        dy = Math.min(36, Math.max(4, (vp.y - (plainFlick.height - edge)) * 0.35));
                    else if (vp.y < edge)
                        dy = -Math.min(36, Math.max(4, (edge - vp.y) * 0.35));
                    if (dy === 0)
                        return;
                    var before = plainFlick.contentY;
                    plainFlick.scrollPlainBy(dy);
                    if (plainFlick.contentY === before)
                        return;
                    var tp = plainText.mapFromItem(null, scene.x, scene.y);
                    var cx = Math.max(0, Math.min(plainText.width, tp.x));
                    var cy = Math.max(0, Math.min(plainText.height, tp.y));
                    plainText.moveCursorSelection(plainText.positionAt(cx, cy), TextEdit.SelectCharacters);
                }
            }

            SelectableText {
                id: plainText
                x: 0
                y: headerBlock.height
                width: plainFlick.width
                height: Math.max(implicitHeight, plainFlick.height - headerBlock.height)
                leftPadding: Theme.lg
                rightPadding: Theme.lg
                topPadding: Theme.lg
                bottomPadding: Theme.lg
                copyAllWhenUnselected: false
                text: root.plainBody
                color: Theme.text
                font.pixelSize: root.readerFont === "small" ? Theme.fontSmall : root.readerFont === "large" ? Theme.fontMedium
                                                                                                              + 3 : Theme.fontBase
                                                                                                              + 1

                PointHandler {
                    id: plainDragObserver
                    acceptedButtons: Qt.LeftButton
                    target: null
                    grabPermissions: PointerHandler.TakeOverForbidden
                }
            }
        }

        // --- body: sanitized HTML --------------------------------------
        Item {
            anchors.fill: parent
            visible: root.isHtml

            Loader {
                id: bodyLoader
                anchors.fill: parent
                visible: root.isHtml
                active: root.message !== undefined && root.isHtml
                sourceComponent: webComp
                onLoaded: root.reloadHtml()
            }

            // Right-clicks over a link open our menu instead of Chromium's
            // default (whose "Copy link" is unreliable with sanitized HTML).
            // Anything else (including non-link right-clicks) passes through
            // untouched, so text selection and Chromium's menu keep working.
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.RightButton
                onPressed: mouse => {
                    if (mouse.button === Qt.RightButton && root.hoveredLinkUrl !== "") {
                        linkContextMenu.linkUrl = root.hoveredLinkUrl;
                        linkContextMenu.popup();
                        mouse.accepted = true;
                    } else {
                        mouse.accepted = false;
                    }
                }
            }
        }

        // --- header + attachments (scrolls with the body) --------------
        // Wheel events over it fall through to the body underneath: nothing
        // in here takes the wheel.
        Rectangle {
            id: headerBlock
            y: -root.contentScrollY
            width: parent.width - root.scrollGutter
            height: headerStack.implicitHeight
            color: Theme.bg
            onHeightChanged: root.syncSpacer()

            ColumnLayout {
                id: headerStack
                width: parent.width
                spacing: 0

                // --- header -------------------------------------------------------
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: headerCol.implicitHeight + Theme.lg * 2
                    color: Theme.bg

                    Rectangle {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: 1
                        color: Theme.border
                    }

                    ColumnLayout {
                        id: headerCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: Theme.lg
                        spacing: Theme.md

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.sm
                            IconButton {
                                visible: root.showBack
                                Layout.alignment: Qt.AlignTop
                                text: Icons.arrowBack
                                iconFont: true
                                tooltip: qsTr("Back to the list")
                                onClicked: root.backRequested()
                            }
                            SelectableText {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: root.message ? root.message.subject : ""
                                color: Theme.text
                                font.pixelSize: Theme.fontTitle
                                font.bold: true
                                wrapMode: TextEdit.Wrap
                            }
                        }

                        // Sender block: avatar + display name / address + recipient.
                        // Extra lines (To/Cc/full date) collapse behind the chevron
                        // on narrow panes; actions live on their own row below.
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.md

                            Avatar {
                                Layout.alignment: Qt.AlignTop
                                implicitWidth: Math.round(36 * Theme.uiScale)
                                implicitHeight: Math.round(36 * Theme.uiScale)
                                badge: root.message
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                spacing: 0
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.sm
                                    SelectableText {
                                        text: root.sender.name
                                        color: Theme.text
                                        font.pixelSize: Theme.fontBase
                                        font.bold: true
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                    }
                                    Label {
                                        Layout.alignment: Qt.AlignTop
                                        // `date_key` names the one case whose text is
                                        // a word; mailcore cannot translate it itself
                                        // (see feed::ShortDate).
                                        text: !root.message ? "" : root.message.date_key === "yesterday" ? qsTr(
                                                                                                               "Yesterday") :
                                                                                                           root.message.date
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontSmall
                                    }
                                }
                                SelectableText {
                                    visible: root.sender.addr !== "" && root.sender.addr !== root.sender.name
                                    text: root.sender.addr
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontSmall
                                    wrapMode: TextEdit.WrapAnywhere
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                }
                                Label {
                                    visible: !root.headerExpanded && root.toLine !== ""
                                    text: qsTr("To %1").arg(root.toLine)
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontSmall
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }
                                // A differing Reply-To is shown inline (not just in
                                // the Headers dialog): replies go there, not to From.
                                SelectableText {
                                    visible: root.replyToDiffers
                                    text: qsTr("Replies go to %1, not to the sender").arg(root.replyToAddr)
                                    color: Theme.danger
                                    font.pixelSize: Theme.fontSmall
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                }
                            }

                            IconButton {
                                text: root.headerExpanded ? Icons.expandMore : Icons.chevronRight
                                iconFont: true
                                fontSize: Theme.fontMedium
                                tooltip: root.headerExpanded ? qsTr("Hide details") : qsTr("Show details")
                                onClicked: root.headerExpanded = !root.headerExpanded
                            }
                        }

                        // Expanded details: full From/To/Cc/date (same source as the
                        // Headers dialog, inline so nothing needs copying around).
                        GridLayout {
                            Layout.fillWidth: true
                            visible: root.headerExpanded
                            columns: 2
                            columnSpacing: Theme.md
                            rowSpacing: Theme.xs

                            Label {
                                Layout.alignment: Qt.AlignTop
                                text: qsTr("From")
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSmall
                            }
                            SelectableText {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: root.headersInfo.from || root.sender.addr
                                color: Theme.text
                                font.pixelSize: Theme.fontSmall
                                wrapMode: TextEdit.WrapAnywhere
                            }
                            Label {
                                Layout.alignment: Qt.AlignTop
                                text: qsTr("To")
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSmall
                            }
                            SelectableText {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: root.toLine
                                color: Theme.text
                                font.pixelSize: Theme.fontSmall
                                wrapMode: TextEdit.WrapAnywhere
                            }
                            Label {
                                Layout.alignment: Qt.AlignTop
                                text: qsTr("Cc")
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSmall
                                visible: root.ccLine !== ""
                            }
                            SelectableText {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: root.ccLine
                                color: Theme.text
                                font.pixelSize: Theme.fontSmall
                                wrapMode: TextEdit.WrapAnywhere
                                visible: text !== ""
                            }
                            Label {
                                Layout.alignment: Qt.AlignTop
                                text: qsTr("Date")
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSmall
                            }
                            SelectableText {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: root.fullDate
                                color: Theme.text
                                font.pixelSize: Theme.fontSmall
                            }
                            Label {
                                Layout.alignment: Qt.AlignTop
                                text: qsTr("Reply-To")
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSmall
                                visible: (root.headersInfo.reply_to || "") !== ""
                            }
                            SelectableText {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: root.headersInfo.reply_to || ""
                                color: root.replyToDiffers ? Theme.danger : Theme.text
                                font.pixelSize: Theme.fontSmall
                                wrapMode: TextEdit.WrapAnywhere
                                visible: (root.headersInfo.reply_to || "") !== ""
                            }
                        }

                        // Actions on their own row (right-aligned, as before).
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.xs
                            Item {
                                Layout.fillWidth: true
                            }
                            IconButton {
                                text: Icons.reply
                                iconFont: true
                                tooltip: qsTr("Reply (R)")
                                onClicked: root.replyRequested()
                            }
                            IconButton {
                                text: Icons.forward
                                iconFont: true
                                tooltip: qsTr("Forward (F)")
                                onClicked: root.forwardRequested()
                            }
                            IconButton {
                                text: root.message && root.message.starred ? Icons.star : Icons.starBorder
                                iconFont: true
                                contentColor: root.message && root.message.starred ? Theme.star : Theme.text
                                tooltip: qsTr("Star (S)")
                                onClicked: root.starRequested()
                            }
                            IconButton {
                                text: Icons.trash
                                iconFont: true
                                tooltip: qsTr("Delete (Del)")
                                contentColor: Theme.danger
                                onClicked: root.deleteRequested()
                            }
                            IconButton {
                                visible: root.backend ? root.backend.can_toggle_colors(root.isHtml, root.htmlColored,
                                                                                       Theme.dark, root.fitBelow) :
                                                        false
                                text: root.originalColors ? Icons.darkMode : Icons.invertColors
                                iconFont: true
                                tooltip: root.originalColors ? (Theme.dark ? qsTr("Darken to match the theme") : qsTr(
                                                                                 "Fit to screen")) : (Theme.dark ? qsTr(
                                                                                                                       "Show original colours") :
                                                                                                                   qsTr("Original layout"))
                                onClicked: root.originalColors = !root.originalColors
                            }
                            IconButton {
                                text: root.isFullscreen ? Icons.closeFullscreen : Icons.openFullscreen
                                iconFont: true
                                tooltip: root.isFullscreen ? qsTr("Exit full screen") : qsTr("Enter full screen")
                                onClicked: root.fullscreenRequested()
                            }
                            IconButton {
                                text: Icons.moreVert
                                iconFont: true
                                tooltip: qsTr("More actions")
                                onClicked: moreMenu.popup()
                            }
                        }
                    }
                }

                // --- calendar event card -----------------------------------------
                EventCard {
                    Layout.fillWidth: true
                    Layout.margins: Theme.md
                    visible: !!root.message && !!root.message.event
                    event: root.message ? root.message.event : null
                    onOpenClicked: {
                        if (root.message && root.message.event && root.message.event.attachment_id !== undefined
                                && root.message.event.attachment_id !== null) {
                            root.openOne({
                                             "id": root.message.event.attachment_id,
                                             "file_name": root.message.event.save_name || ""
                                         });
                        }
                    }
                    onSaveClicked: {
                        if (root.message && root.message.event && root.message.event.attachment_id !== undefined
                                && root.message.event.attachment_id !== null) {
                            root.saveOne({
                                             "id": root.message.event.attachment_id,
                                             "file_name": root.message.event.save_name || ""
                                         });
                        }
                    }
                }

                // --- delivery report (bounce) --------------------------------------
                ReportCard {
                    Layout.fillWidth: true
                    Layout.margins: Theme.md
                    visible: !!root.message && !!root.message.report
                    report: root.message ? root.message.report : null
                    downloading: !!root.backend && root.backend.busy
                    onResendClicked: root.resendRequested()
                    onOpenOriginalClicked: (path, uid) => root.openOriginalRequested(path, uid)
                    onDownloadClicked: root.downloadInline(qsTr("Downloading report…"))
                }

                // --- contact cards (.vcf) ------------------------------------------
                Repeater {
                    model: (root.message && root.message.contacts) ? root.message.contacts : []

                    delegate: ContactCard {
                        required property var modelData

                        Layout.fillWidth: true
                        Layout.margins: Theme.md
                        contact: modelData
                        downloading: !!root.backend && root.backend.busy
                        onOpenClicked: root.openOne({
                                                        "id": modelData.attachment_id,
                                                        "file_name": modelData.save_name || ""
                                                    })
                        onSaveClicked: root.saveOne({
                                                        "id": modelData.attachment_id,
                                                        "file_name": modelData.save_name || ""
                                                    })
                        onDownloadClicked: root.downloadInline(qsTr("Downloading contact card…"))
                    }
                }

                // --- attached mails (.eml) -----------------------------------------
                Repeater {
                    model: (root.message && root.message.attached_messages) ? root.message.attached_messages : []

                    delegate: AttachedMessageCard {
                        required property var modelData

                        Layout.fillWidth: true
                        Layout.margins: Theme.md
                        mail: modelData
                        downloading: !!root.backend && root.backend.busy
                        onOpenClicked: root.openOne({
                                                        "id": modelData.attachment_id,
                                                        "file_name": modelData.save_name || ""
                                                    })
                        onSaveClicked: root.saveOne({
                                                        "id": modelData.attachment_id,
                                                        "file_name": modelData.save_name || ""
                                                    })
                        onDownloadClicked: root.downloadInline(qsTr("Downloading attached message…"))
                    }
                }

                // --- inline images not downloaded ----------------------------------
                // Mail cached before sync kept inline bytes shows their alt
                // text; the feed counts them (`missing_inline_images`).
                Rectangle {
                    id: inlineNotice

                    readonly property int missing: root.isHtml && root.message && root.message.missing_inline_images
                                                   ? root.message.missing_inline_images : 0

                    Layout.fillWidth: true
                    Layout.margins: Theme.md
                    implicitHeight: inlineRow.implicitHeight + Theme.sm * 2
                    visible: missing > 0
                    radius: Theme.radius
                    color: Theme.bgAlt
                    border.width: 1
                    border.color: Theme.border

                    RowLayout {
                        id: inlineRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.margins: Theme.sm
                        spacing: Theme.sm
                        Label {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            text: inlineNotice.missing === 1 ? qsTr("1 inline image not downloaded") : qsTr(
                                                                   "%1 inline images not downloaded").arg(
                                                                   inlineNotice.missing)
                            color: Theme.text
                            wrapMode: Text.WordWrap
                        }
                        AppButton {
                            text: root.backend && root.backend.busy ? qsTr("Downloading…") : qsTr("Download")
                            enabled: !(root.backend && root.backend.busy)
                            onClicked: root.downloadInline()
                        }
                    }
                }

                // --- attachments --------------------------------------------------
                // Names/sizes sync with the mail; bytes stay on the server until the
                // user explicitly opens or saves a file (offline-first). Opening
                // downloads into a temp copy for the system viewer; saving downloads
                // too when the bytes are not cached yet.
                // Inline images are part of the body and not listed here.
                Rectangle {
                    Layout.fillWidth: true
                    Layout.margins: Theme.md
                    implicitHeight: attachCol.implicitHeight + Theme.sm * 2
                    visible: root.fileAttachments.length > 0
                    radius: Theme.radius
                    color: Theme.bgAlt
                    border.width: 1
                    border.color: Theme.border

                    ColumnLayout {
                        id: attachCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: Theme.sm
                        spacing: Theme.xs

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.sm
                            Label {
                                text: Icons.attachFile
                                font.family: Icons.fontFamily
                            }
                            Label {
                                Layout.fillWidth: true
                                text: qsTr("%n attachment(s)", "", root.fileAttachments.length)
                                color: Theme.text
                                font.pixelSize: Theme.fontSmall
                                font.bold: true
                                elide: Text.ElideRight
                            }
                            AppButton {
                                text: qsTr("Save all")
                                visible: root.fileAttachments.length > 1
                                onClicked: root.saveAll()
                            }
                        }

                        Repeater {
                            model: root.fileAttachments
                            RowLayout {
                                id: fileRow
                                Layout.fillWidth: true
                                spacing: Theme.sm
                                required property var modelData
                                Label {
                                    Layout.fillWidth: true
                                    text: root.displayName(fileRow.modelData)
                                    color: Theme.text
                                    font.pixelSize: Theme.fontSmall
                                    elide: Text.ElideRight
                                }
                                Label {
                                    text: fileRow.modelData.size_text || ""
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontTiny
                                }
                                AppButton {
                                    text: qsTr("Open")
                                    onClicked: root.openOne(fileRow.modelData)
                                }
                                AppButton {
                                    text: qsTr("Save")
                                    onClicked: root.saveOne(fileRow.modelData)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // --- statusline: hovered link URL (floating overlay) ------------------
    // Anchored over the bottom-left corner like a browser status bubble. It
    // is NOT a layout child, so showing/hiding it never shifts content.
    Rectangle {
        anchors.left: parent.left
        anchors.leftMargin: Theme.md
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.md
        width: Math.min(statusLabel.implicitWidth + Theme.sm * 2, parent.width - Theme.md * 2)
        implicitHeight: Math.round(28 * Theme.uiScale)
        visible: root.hoveredLinkUrl !== ""
        radius: Theme.radius
        color: Theme.bgAlt
        border.width: 1
        border.color: Theme.border
        z: 10

        Label {
            id: statusLabel
            anchors.fill: parent
            anchors.leftMargin: Theme.sm
            anchors.rightMargin: Theme.sm
            verticalAlignment: Text.AlignVCenter
            text: root.hoveredLinkUrl
            color: Theme.textMuted
            font.pixelSize: Theme.fontTiny
            elide: Text.ElideRight
            textFormat: Text.PlainText
        }
    }

    Component {
        id: webComp
        WebEngineView {
            backgroundColor: root.docBackground
            settings.javascriptEnabled: false
            // Inline cid:/data: images must render even when remote is
            // blocked, and the sanitizer already removed remote URLs — so
            // image loading stays on. Remote blocking for the allow-listed
            // case is enforced here: local content may only reach out when
            // the user consented (setting or Show-once).
            settings.autoLoadImages: true
            settings.localContentCanAccessRemoteUrls: root.effectiveAutoLoad()
            settings.pluginsEnabled: false
            // No-network hardening (verified against the Qt 6 WebEngineSettings
            // docs; several of these already default off, set explicitly so a
            // Qt default change cannot silently start leaking):
            // - local files: the mail document must not reach file:// URLs.
            // - DNS prefetch: no resolving link domains on load/hover.
            // - hyperlink auditing: no <a ping> beacons (also stripped).
            // - page icons: loadHtml documents have no favicon to fetch.
            // - local storage: no JS exists to use it.
            // - drop navigation: dropping a URL/file must not navigate away.
            // - JS popups: no JS exists to open them.
            settings.localContentCanAccessFileUrls: false
            settings.dnsPrefetchEnabled: false
            settings.hyperlinkAuditingEnabled: false
            settings.autoLoadIconsForPage: false
            settings.localStorageEnabled: false
            settings.navigateOnDropEnabled: false
            settings.javascriptCanOpenWindows: false
            // `hoveredUrl` is a QUrl: stringify explicitly, "" when the mouse
            // leaves a link (which hides the statusline again).
            onLoadingChanged: loadingInfo => {
                if (loadingInfo.status === WebEngineLoadingInfo.LoadSucceededStatus)
                    root.syncSpacer();
            }
            onLinkHovered: hoveredUrl => {
                root.hoveredLinkUrl = hoveredUrl ? hoveredUrl.toString() : "";
            }
            // Clicking a link must not navigate the reader away from the
            // mail. The request is blocked FIRST, before any handling below:
            // even if that handling hit an error, the message stays put.
            // http(s)/mailto links then either open directly in the system
            // browser / mail client or land in the examine dialog first
            // (default per `link_click_action`). Forms and odd schemes are
            // ignored. Our own loadHtml calls are untouched, or the body
            // would never render.
            // Clicking a link must not navigate the reader away from the
            // mail. Qt 6 API, verified against the Qt 6.11 headers and docs:
            // the type lives on `WebEngineNavigationRequest`
            // (`LinkClickedNavigation`, …) — `WebEngineView.NavigationType…`
            // does not exist in QML and fails silently — and the verdict is
            // `request.accept()` / `request.reject()`, not `request.action`.
            // Only TypedNavigation (our own loadHtml) is accepted; everything
            // else is rejected, so the message stays put no matter what.
            // http(s)/mailto clicks then either open directly in the system
            // browser / mail client or land in the examine dialog first
            // (default per `link_click_action`).
            onNavigationRequested: request => {
                if (request.navigationType === WebEngineNavigationRequest.TypedNavigation) {
                    request.accept();
                    return;
                }
                request.reject();
                if (request.navigationType !== WebEngineNavigationRequest.LinkClickedNavigation)
                    return;
                root.handleLinkUrl(request.url.toString());
            }

            // Middle-click / Ctrl+click asks for a new window instead of a
            // navigation. Never open one (the mail stays put); treat it like
            // a normal click. Left unhandled the load would just fail, but
            // routing it keeps every click consistent.
            onNewWindowRequested: request => {
                root.handleLinkUrl(request.requestedUrl.toString());
            }
        }
    }

    // --- overflow menu ----------------------------------------------------
    // Less-common actions live here; shortcuts (R/F/A/M/…) still work.
    AppMenu {
        id: moreMenu

        AppMenuItem {
            glyph: Icons.replyAll
            label: qsTr("Reply all")
            onTriggered: root.replyAllRequested()
        }
        AppMenuItem {
            glyph: Icons.archive
            label: qsTr("Archive (A)")
            onTriggered: root.archiveRequested()
        }
        AppMenuItem {
            glyph: Icons.driveFileMove
            label: qsTr("Move to… (M)")
            onTriggered: root.moveRequested()
        }
        AppMenuItem {
            glyph: Icons.deleteForever
            label: qsTr("Delete permanently…")
            onTriggered: root.purgeRequested()
        }
        AppMenuItem {
            glyph: Icons.search
            label: qsTr("Find similar")
            onTriggered: root.findSimilarRequested()
        }
        AppMenu {
            title: qsTr("Save as .eml")
            icon.name: Icons.fileDownload

            AppMenuItem {
                glyph: Icons.attachFile
                label: qsTr("Everything (all attachments)…")
                onTriggered: exportEmlDialog.openFor(root.folderPath, root.messageUid, undefined, "all")
            }
            AppMenuItem {
                glyph: Icons.image
                label: qsTr("Inline images only…")
                onTriggered: exportEmlDialog.openFor(root.folderPath, root.messageUid, undefined, "inline_only")
            }
            AppMenuItem {
                glyph: Icons.block
                label: qsTr("Without any attachments…")
                onTriggered: exportEmlDialog.openFor(root.folderPath, root.messageUid, undefined, "none")
            }
        }
        MenuSeparator {}
        AppMenuItem {
            glyph: Icons.info
            label: qsTr("Show headers…")
            onTriggered: root.openHeaders()
        }
        // Remote images the sanitizer blocked (tracking protection): shown
        // once for this message only, on request.
        AppMenuItem {
            visible: root.isHtml && root.hasRemote && !root.effectiveAutoLoad()
            height: visible ? implicitHeight : 0
            glyph: Icons.imageBlocked
            label: qsTr("Show remote images")
            onTriggered: root.showRemoteOnce()
        }
    }

    // --- link context menu ------------------------------------------------
    // Themed AppMenu (same as everywhere else), opened at the cursor via
    // popup(). Only shown for right-clicks directly over a link — the
    // MouseArea above decides, using the last linkHovered URL.
    AppMenu {
        id: linkContextMenu
        property string linkUrl: ""

        AppMenuItem {
            glyph: Icons.link
            label: qsTr("Copy link")
            onTriggered: {
                if (linkContextMenu.linkUrl !== "")
                    root.copyText(linkContextMenu.linkUrl);
            }
        }
        AppMenuItem {
            glyph: Icons.info
            label: qsTr("Examine link…")
            onTriggered: {
                root.openExamineDialog(linkContextMenu.linkUrl);
            }
        }
    }

    // Hidden clipboard helper for copyText(). Zero-size and invisible; the
    // selectAll/copy calls still hit the system clipboard.
    TextEdit {
        id: clipboardHelper
        visible: false
        width: 0
        height: 0
    }

    // --- examine link dialog ----------------------------------------------
    // Shows the full URL (selectable) plus its parsed scheme/host/path, so
    // a suspicious link can be inspected before opening it. Same Dialog
    // pattern as the Headers dialog below.
    Dialog {
        id: examineLinkDialog
        title: qsTr("Examine link")
        modal: true
        anchors.centerIn: parent
        width: Math.min(parent ? parent.width - 80 : 480, 480)
        padding: Theme.lg
        property string url: ""
        readonly property var info: root.linkInfo(examineLinkDialog.url)

        background: Rectangle {
            color: Theme.bg
            radius: Theme.radiusLg
            border.width: 1
            border.color: Theme.border
        }

        footer: RowLayout {
            spacing: Theme.sm
            Item {
                Layout.fillWidth: true
            }
            AppButton {
                Layout.bottomMargin: Theme.md
                text: qsTr("Open in browser")
                onClicked: {
                    Qt.openUrlExternally(examineLinkDialog.url);
                    examineLinkDialog.close();
                }
            }
            AppButton {
                Layout.bottomMargin: Theme.md
                text: qsTr("Copy")
                onClicked: root.copyText(examineLinkDialog.url)
            }
            AppButton {
                Layout.rightMargin: Theme.lg
                Layout.bottomMargin: Theme.md
                text: qsTr("Close")
                onClicked: examineLinkDialog.close()
            }
        }

        contentItem: ColumnLayout {
            spacing: Theme.xs

            Label {
                text: qsTr("Address")
                color: Theme.textMuted
                font.pixelSize: Theme.fontSmall
            }
            TextArea {
                Layout.fillWidth: true
                readOnly: true
                selectByMouse: true
                text: examineLinkDialog.url
                textFormat: TextArea.PlainText
                wrapMode: TextArea.WrapAnywhere
                color: Theme.text
                font.family: "monospace"
                font.pixelSize: Theme.fontTiny
                background: Rectangle {
                    color: Theme.bgAlt
                    radius: Theme.radius
                }
            }
            Label {
                text: qsTr("Scheme")
                color: Theme.textMuted
                font.pixelSize: Theme.fontSmall
            }
            Label {
                Layout.fillWidth: true
                text: examineLinkDialog.info.scheme || "—"
                color: Theme.text
                font.pixelSize: Theme.fontSmall
                textFormat: Text.PlainText
            }
            Label {
                text: qsTr("Domain")
                color: Theme.textMuted
                font.pixelSize: Theme.fontSmall
            }
            Label {
                Layout.fillWidth: true
                text: examineLinkDialog.info.host || "—"
                color: Theme.text
                font.pixelSize: Theme.fontSmall
                textFormat: Text.PlainText
            }
            Label {
                text: qsTr("Path")
                color: Theme.textMuted
                font.pixelSize: Theme.fontSmall
            }
            Label {
                Layout.fillWidth: true
                text: examineLinkDialog.info.path || "—"
                color: Theme.text
                font.pixelSize: Theme.fontSmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
            }
        }
    }

    // --- empty state ------------------------------------------------------
    Column {
        anchors.centerIn: parent
        spacing: Theme.sm
        visible: root.message === undefined
        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: Icons.mail
            font.family: Icons.fontFamily
            font.pixelSize: 40
            color: Theme.textMuted
            opacity: 0.6
        }
        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: qsTr("Select a message to read it")
            color: Theme.textMuted
            font.pixelSize: Theme.fontBase
        }
    }

    // --- save dialogs -----------------------------------------------------
    FileDialog {
        id: saveOneDialog
        title: qsTr("Save attachment")
        fileMode: FileDialog.SaveFile
        property int attachmentId: -1
        onAccepted: {
            if (root.backend && root.backend.save_attachment) {
                root.statusMessage(qsTr("Saving…"));
                var r = root.backend.save_attachment(attachmentId, selectedFile.toString());
                if (r !== "")
                    root.errorMessage(qsTr("Could not save attachment"), r);
            }
        }
    }

    FolderDialog {
        id: saveAllDialog
        title: qsTr("Save all attachments")
        onAccepted: {
            if (root.backend && root.backend.save_all_attachments) {
                root.statusMessage(qsTr("Saving…"));
                var r = root.backend.save_all_attachments(root.folderId, root.messageUid, selectedFolder.toString());
                if (r !== "")
                    root.errorMessage(qsTr("Could not save attachments"), r);
            }
        }
    }

    EmlExportDialog {
        id: exportEmlDialog
        backend: root.backend
        accountId: root.accountId
        onStatusMessage: text => root.statusMessage(text)
        onExportFailed: message => root.errorMessage(qsTr("Could not save .eml"), message)
    }

    // --- headers dialog ---------------------------------------------------
    AppDialog {
        id: headersDialog
        title: qsTr("Headers")
        subtitle: qsTr("Full message headers")
        preferredWidth: 520
        preferredHeight: 560
        minWidth: 380
        minHeight: 280

        footer: RowLayout {
            spacing: Theme.sm
            Item {
                Layout.fillWidth: true
            }
            AppButton {
                Layout.rightMargin: Theme.lg
                Layout.bottomMargin: Theme.md
                text: qsTr("Close")
                onClicked: headersDialog.close()
            }
        }

        // A Dialog has one content item. The old layout put GridLayout and
        // ColumnLayout next to each other as siblings, so they overlapped and
        // the expanded raw headers could not scroll.
        contentItem: ScrollView {
            id: headersScroll
            clip: true
            contentWidth: availableWidth
            ScrollWheel {
                flickable: headersScroll.contentItem as Flickable
            }

            ColumnLayout {
                width: headersScroll.availableWidth
                spacing: Theme.md

                GridLayout {
                    Layout.fillWidth: true
                    columns: 2
                    columnSpacing: Theme.md
                    rowSpacing: Theme.xs

                    Label {
                        Layout.alignment: Qt.AlignTop
                        text: qsTr("From")
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                    }
                    SelectableText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: root.headersInfo.from || ""
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                        wrapMode: TextEdit.WrapAnywhere
                    }
                    Label {
                        Layout.alignment: Qt.AlignTop
                        text: qsTr("To")
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                    }
                    SelectableText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: root.joinAddrs(root.headersInfo.to)
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                        wrapMode: TextEdit.WrapAnywhere
                    }
                    Label {
                        Layout.alignment: Qt.AlignTop
                        text: qsTr("Cc")
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                        visible: root.joinAddrs(root.headersInfo.cc) !== ""
                    }
                    SelectableText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: root.joinAddrs(root.headersInfo.cc)
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                        wrapMode: TextEdit.WrapAnywhere
                        visible: text !== ""
                    }
                    Label {
                        Layout.alignment: Qt.AlignTop
                        text: qsTr("Date")
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                    }
                    SelectableText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: root.headersInfo.date || ""
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                    }
                    Label {
                        Layout.alignment: Qt.AlignTop
                        text: qsTr("Subject")
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                    }
                    SelectableText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: root.headersInfo.subject || ""
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                        wrapMode: TextEdit.Wrap
                    }
                    Label {
                        Layout.alignment: Qt.AlignTop
                        text: qsTr("Message-ID")
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                        visible: (root.headersInfo.message_id || "") !== ""
                    }
                    SelectableText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: root.headersInfo.message_id || ""
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                        wrapMode: TextEdit.WrapAnywhere
                        visible: text !== ""
                    }
                    Label {
                        Layout.alignment: Qt.AlignTop
                        text: qsTr("Reply-To")
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                        visible: (root.headersInfo.reply_to || "") !== ""
                    }
                    SelectableText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: root.headersInfo.reply_to || ""
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                        wrapMode: TextEdit.WrapAnywhere
                        visible: text !== ""
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: disclosureRow.implicitHeight + Theme.xs * 2
                    color: disclosureHover.hovered ? Theme.hover : "transparent"
                    radius: Theme.radius

                    RowLayout {
                        id: disclosureRow
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: Theme.xs
                        spacing: Theme.xs
                        Label {
                            text: rawHeaders.visible ? Icons.expandMore : Icons.chevronRight
                            font.family: Icons.fontFamily
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontMedium
                        }
                        Label {
                            text: qsTr("Complete headers")
                            color: Theme.text
                            font.pixelSize: Theme.fontSmall
                        }
                    }
                    HoverHandler {
                        id: disclosureHover
                    }
                    TapHandler {
                        onTapped: rawHeaders.visible = !rawHeaders.visible
                    }
                }
                TextArea {
                    id: rawHeaders
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? implicitHeight + Theme.md * 2 : 0
                    visible: false
                    text: root.headersInfo.raw || qsTr(
                              "Complete headers are unavailable until this message is downloaded again.")
                    readOnly: true
                    selectByMouse: true
                    wrapMode: TextArea.WrapAnywhere
                    textFormat: TextArea.PlainText
                    color: Theme.text
                    font.family: "monospace"
                    font.pixelSize: Theme.fontTiny
                    background: Rectangle {
                        color: Theme.bgAlt
                        radius: Theme.radius
                    }
                }
            }
        }
    }
}
