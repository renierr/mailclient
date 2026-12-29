import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine
import QtQuick.Dialogs
import QtCore

import Mailclient
import "components"

// Standalone `.eml` reader. Reading, parsing, sanitizing and attachment
// extraction are mailcore's (`mailcore::eml`), done off the GUI thread; QML
// only places the shared document on screen. Like the mail reader it is one
// scrolling page: the header overlays the top of the body and moves with it.
AppDialog {
    id: root

    property var backend
    property string readerFont: "normal"
    property real plainZoom: 1
    property real htmlBoost: 1
    readonly property real htmlZoom: Theme.uiScale * root.htmlBoost * (root.backend ? root.backend.reader_text_scale(
                                                                                          root.readerFont) : 1)

    property string emlPath: ""
    property var message
    property string error: ""
    property string notice: ""
    property bool allowRemote: false
    property bool loading: false
    // Answers to older requests (another file, remote toggled) are dropped.
    property int request: 0
    // The header overlay stops short of the body's own scrollbar.
    readonly property int scrollGutter: 12
    readonly property bool isHtml: root.message !== undefined && root.message !== null && root.message.is_html === true
    readonly property WebEngineView webView: bodyLoader.item as WebEngineView
    property real htmlScrollY: 0
    property bool webLoading: false
    readonly property real contentScrollY: root.isHtml ? root.htmlScrollY : plainFlick.contentY
    readonly property string paintMode: root.backend && root.message ? root.backend.reader_paint(
                                                                           root.message.html_colored === true,
                                                                           Theme.dark, false) : "theme"
    readonly property color docBackground: {
        var p = root.backend ? FeedJson.parse(root.backend.reader_palette_json(root.paintMode, JSON.stringify(
                                                                                   root.themeColors())), ({})) : ({});
        return p.paper || Theme.bg;
    }

    title: root.message ? root.message.subject : qsTr("EML viewer")
    subtitle: root.emlPath
    preferredWidth: 820
    preferredHeight: 640
    minWidth: 360
    minHeight: 300
    rememberGeometry: true
    showHeaderCloseButton: true

    function openFile(path) {
        root.emlPath = (path === undefined || path === null) ? "" : path.toString();
        root.allowRemote = false;
        root.message = undefined;
        root.error = "";
        root.notice = "";
        root.reload();
        root.open();
    }

    function openPicker() {
        emlPicker.open();
    }

    function reload() {
        if (root.emlPath === "" || !root.backend)
            return;
        root.request += 1;
        root.loading = true;
        root.backend.render_eml_file(root.emlPath, root.allowRemote, root.request);
    }

    function themeColors() {
        return {
            "paper": Theme.bg.toString(),
            "ink": Theme.text.toString(),
            "link": Theme.accent.toString(),
            "quote": Theme.textMuted.toString(),
            "rule": Theme.border.toString()
        };
    }

    function renderDocument() {
        if (!root.webView || !root.isHtml || !root.backend) {
            if (root.backend && root.backend.clear_reader_document)
                root.backend.clear_reader_document(1);
            return;
        }
        var url = root.backend.reader_document_url(1, root.message.body_html, JSON.stringify({
                                                                                                 "paint": root.paintMode,
                                                                                                 "theme": root.themeColors(
                                                                                                              ),
                                                                                                 "allow_remote":
                                                                                                 root.allowRemote,
                                                                                                 "top_space": Math.ceil(
                                                                                                                  headerBlock.height),
                                                                                                 "scale": 1,
                                                                                                 "fit": true,
                                                                                                 "extra_css":
                                                                                                 Theme.readerCss(
                                                                                                     root.htmlZoom)
                                                                                             }));
        if (url === "")
            return;
        root.webLoading = true;
        root.htmlScrollY = 0;
        root.webView.url = url;
    }

    // Keep the document's top spacer as tall as the header overlay and
    // reconcile `htmlScrollY` against the page's real `window.scrollY`.
    function syncSpacer() {
        Qt.callLater(root.runSyncSpacer);
    }

    function runSyncSpacer() {
        if (!root.isHtml || !root.webView || root.webLoading)
            return;
        var h = Math.ceil(headerBlock.height);
        root.webView.runJavaScript("(function(){var e=document.getElementById('mc-top');if(e)e.style.height='" + h
                                   + "px';return window.scrollY||0;})()", WebEngineScript.ApplicationWorld, function (
                                       y) {
                                       if (!root.webLoading && root.isHtml)
                                           root.htmlScrollY = (typeof y === "number" && y > 0) ? y : 0;
                                   });
    }

    function linkInfo(url) {
        return root.backend ? FeedJson.parse(root.backend.link_info_json(url || ""), ({})) : ({});
    }

    function handleLinkUrl(url) {
        if (root.linkInfo(url).safe !== true)
            return;
        examineLinkDialog.url = url;
        examineLinkDialog.open();
    }

    function copyText(s) {
        clipboardHelper.text = s;
        clipboardHelper.selectAll();
        clipboardHelper.copy();
        clipboardHelper.clear();
    }

    function saveAttachment(a) {
        saveDialog.attachmentIndex = a.index;
        var base = StandardPaths.writableLocation(StandardPaths.DownloadLocation);
        saveDialog.selectedFile = root.backend.file_url_in(base.toString(), a.file_name || "");
        saveDialog.open();
    }

    onMessageChanged: Qt.callLater(root.renderDocument)
    onHtmlZoomChanged: if (root.visible)
                           Qt.callLater(root.renderDocument)
    onAllowRemoteChanged: root.reload()
    onClosed: {
        if (root.backend && root.backend.clear_reader_document)
            root.backend.clear_reader_document(1);
    }

    Connections {
        target: Theme
        function onDarkChanged() {
            root.renderDocument();
        }
    }

    Connections {
        target: root.backend
        function onEml_rendered(request, result) {
            if (request !== root.request)
                return;
            root.loading = false;
            var r = FeedJson.parse(result, ({
                                                "ok": false,
                                                "error": qsTr("Could not render this EML file")
                                            }));
            if (r.ok === true) {
                root.message = r.document;
                root.error = "";
            } else {
                root.message = undefined;
                root.error = r.error || qsTr("Could not render this EML file");
            }
        }
        function onEml_attachment_saved(error) {
            root.notice = error === "" ? qsTr("Attachment saved") : qsTr("Could not save attachment: %1").arg(error);
        }
    }

    headerExtra: RowLayout {
        spacing: Theme.sm
        AppButton {
            text: qsTr("Open .eml…")
            onClicked: root.openPicker()
        }
        AppButton {
            visible: root.message !== undefined && root.message !== null && root.message.raw_headers !== ""
            text: qsTr("Headers")
            onClicked: headersDialog.open()
        }
        AppButton {
            visible: root.message !== undefined && root.message !== null && root.message.has_remote_images === true &&
                     !root.allowRemote
            text: qsTr("Show remote images")
            onClicked: root.allowRemote = true
        }
    }

    contentItem: ColumnLayout {
        spacing: Theme.sm

        Label {
            Layout.fillWidth: true
            visible: root.error !== "" || root.notice !== "" || root.loading
            text: root.error !== "" ? root.error : root.notice !== "" ? root.notice : qsTr("Loading…")
            color: root.error !== "" ? Theme.danger : Theme.textMuted
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
        }

        // One scrolling page: the header block overlays the body and moves
        // with its scroll position; the body reserves its height at the top
        // (plain: a y offset; HTML: the document's spacer).
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.message !== undefined && root.message !== null
            clip: true

            Flickable {
                id: plainFlick
                anchors.fill: parent
                visible: !root.isHtml
                contentWidth: width
                contentHeight: headerBlock.height + plainText.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                // Mouse drag selects text; wheel, touchpad and the scrollbar
                // scroll.
                interactive: false
                ScrollBar.vertical: ScrollBar {
                    policy: ScrollBar.AsNeeded
                }

                ScrollWheel {}

                SelectableText {
                    id: plainText
                    y: headerBlock.height
                    width: plainFlick.width
                    leftPadding: Theme.lg
                    rightPadding: Theme.lg
                    topPadding: Theme.lg
                    bottomPadding: Theme.lg
                    copyAllWhenUnselected: false
                    readonly property int baseSize: root.readerFont === "small" ? Theme.fontSmall : root.readerFont
                                                                                  === "large" ? Theme.fontMedium :
                                                                                                Theme.fontBase
                    font.pixelSize: Math.round(baseSize * root.plainZoom)
                    text: root.message && !root.isHtml ? root.message.body_text || "" : ""
                }
            }

            Loader {
                id: bodyLoader
                anchors.fill: parent
                visible: root.isHtml
                active: root.isHtml
                sourceComponent: webComp
                onLoaded: {
                    root.htmlScrollY = 0;
                    root.renderDocument();
                }
                onWidthChanged: root.syncSpacer()
                onHeightChanged: root.syncSpacer()
            }

            Rectangle {
                id: headerBlock
                z: 2
                y: -Math.max(0, root.contentScrollY)
                width: Math.max(0, parent.width - root.scrollGutter)
                height: headerCol.implicitHeight + Theme.lg * 2
                color: Theme.bg
                onHeightChanged: root.syncSpacer()

                EmlHeaderBlock {
                    id: headerCol
                    x: Theme.lg
                    y: Theme.lg
                    width: parent.width - Theme.lg * 2
                    message: root.message
                    onSaveRequested: a => root.saveAttachment(a)
                }
            }
        }
    }

    Component {
        id: webComp
        WebEngineView {
            backgroundColor: root.docBackground
            // Same hardening as the mail reader (MessageView): no scripts,
            // and the page may reach the network only after "Show remote
            // images" (the sanitizer has removed remote URLs until then).
            settings.javascriptEnabled: false
            settings.autoLoadImages: true
            settings.localContentCanAccessRemoteUrls: root.allowRemote
            settings.pluginsEnabled: false
            settings.localContentCanAccessFileUrls: false
            settings.dnsPrefetchEnabled: false
            settings.hyperlinkAuditingEnabled: false
            settings.autoLoadIconsForPage: false
            settings.localStorageEnabled: false
            settings.navigateOnDropEnabled: false
            settings.javascriptCanOpenWindows: false

            onScrollPositionChanged: {
                if (!root.webLoading)
                    root.htmlScrollY = Math.max(0, scrollPosition.y);
            }
            onLoadingChanged: loadingInfo => {
                if (loadingInfo.status === WebEngineLoadingInfo.LoadStartedStatus) {
                    root.webLoading = true;
                    root.htmlScrollY = 0;
                } else if (loadingInfo.status === WebEngineLoadingInfo.LoadSucceededStatus || loadingInfo.status
                           === WebEngineLoadingInfo.LoadFailedStatus || loadingInfo.status
                           === WebEngineLoadingInfo.LoadStoppedStatus) {
                    root.webLoading = false;
                    root.syncSpacer();
                }
            }
            // Only our own in-memory `mcview://` document may navigate; a
            // clicked link lands in the examine dialog, nothing else leaves
            // the page.
            onNavigationRequested: request => {
                var u = request.url.toString();
                if (u.indexOf("mcview://doc/") === 0 && (request.navigationType
                                                         === WebEngineNavigationRequest.TypedNavigation
                                                         || request.navigationType
                                                         === WebEngineNavigationRequest.OtherNavigation)) {
                    request.accept();
                    return;
                }
                request.reject();
                if (request.navigationType === WebEngineNavigationRequest.LinkClickedNavigation)
                    root.handleLinkUrl(u);
            }
            onNewWindowRequested: request => {
                root.handleLinkUrl(request.requestedUrl.toString());
            }
        }
    }

    FileDialog {
        id: emlPicker
        title: qsTr("Open EML message")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Mail files (*.eml)"), qsTr("All files (*)")]
        onAccepted: root.openFile(selectedFile.toString())
    }

    FileDialog {
        id: saveDialog
        title: qsTr("Save attachment")
        fileMode: FileDialog.SaveFile
        property int attachmentIndex: -1
        onAccepted: {
            root.notice = qsTr("Saving…");
            root.backend.save_eml_attachment(root.emlPath, saveDialog.attachmentIndex, selectedFile.toString());
        }
    }

    ExamineLinkDialog {
        id: examineLinkDialog
        info: root.linkInfo(examineLinkDialog.url)
        onCopyRequested: url => root.copyText(url)
    }

    AppDialog {
        id: headersDialog
        title: qsTr("Headers")
        modal: true
        preferredWidth: 640
        preferredHeight: 480
        showHeaderCloseButton: true

        contentItem: ScrollView {
            id: headersScroll
            contentWidth: availableWidth

            SelectableText {
                width: headersScroll.availableWidth
                text: root.message ? root.message.raw_headers : ""
                font.family: "monospace"
                font.pixelSize: Theme.fontSmall
                wrapMode: TextEdit.WrapAnywhere
            }
        }
    }

    TextEdit {
        id: clipboardHelper
        visible: false
        width: 0
        height: 0
    }
}
