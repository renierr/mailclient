import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine
import QtQuick.Dialogs

import Mailclient
import "components"

// Standalone `.eml` reader. Parsing, sanitization and rendering are
// mailcore; QML only places the shared document on screen.
AppDialog {
    id: root

    property var backend
    property string emlPath: ""
    property var message
    property string error: ""
    property bool allowRemote: false

    title: root.message ? root.message.subject || qsTr("(no subject)") : qsTr("EML viewer")
    subtitle: root.emlPath
    preferredWidth: 820
    preferredHeight: 640
    minWidth: 360
    minHeight: 300
    rememberGeometry: true
    showHeaderCloseButton: true

    function openFile(path) {
        var local = (path === undefined || path === null) ? "" : path.toString();
        root.emlPath = local;
        root.allowRemote = false;
        root.message = undefined;
        root.error = "";
        root.reload();
        root.open();
    }

    function openPicker() {
        emlPicker.open();
    }

    function reload() {
        if (root.emlPath === "")
            return;
        var result = FeedJson.parse(root.backend ? root.backend.render_eml_file(root.emlPath, root.allowRemote) : "",
                                    ({
                                         "ok": false,
                                         "error": qsTr("Could not render this EML file")
                                     }));
        if (result.ok === true) {
            root.message = result.document;
            root.error = "";
        } else {
            root.message = undefined;
            root.error = result.error || qsTr("Could not render this EML file");
        }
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
        if (!webView)
            return;
        if (!root.message || root.message.is_html !== true || !root.backend) {
            webView.loadHtml("", "");
            return;
        }
        var paint = root.backend.reader_paint(root.message.html_colored === true, Theme.dark, false);
        var doc = root.backend.reader_document(root.message.body_html, JSON.stringify({
                                                                              "paint": paint,
                                                                              "theme": root.themeColors(),
                                                                              "allow_remote": root.allowRemote,
                                                                              "top_space": 0,
                                                                              "scale": Theme.uiScale,
                                                                              "fit": true,
                                                                              "extra_css": Theme.webScrollbarCss()
                                                                          }));
        webView.loadHtml(doc, "");
    }

    function linkInfo(url) {
        return root.backend ? FeedJson.parse(root.backend.link_info_json(url || ""), ({})) : ({});
    }

    function openExamineDialog(url) {
        linkDialog.url = url;
        linkDialog.open();
    }

    function copyText(s) {
        clipboardHelper.text = s;
        clipboardHelper.selectAll();
        clipboardHelper.copy();
        clipboardHelper.clear();
    }

    onMessageChanged: Qt.callLater(root.renderDocument)
    onAllowRemoteChanged: root.reload()

    Connections {
        target: Theme
        function onDarkChanged() {
            root.renderDocument();
        }
    }

    headerExtra: RowLayout {
        spacing: Theme.sm
        AppButton {
            text: qsTr("Open .eml…")
            onClicked: root.openPicker()
        }
        AppButton {
            visible: root.message && root.message.has_remote_images === true && !root.allowRemote
            text: qsTr("Show remote images")
            onClicked: root.allowRemote = true
        }
    }

    contentItem: ColumnLayout {
        spacing: Theme.sm

        Label {
            Layout.fillWidth: true
            visible: root.error !== ""
            text: root.error
            color: Theme.danger
            wrapMode: Text.Wrap
        }

        EmlHeaderBlock {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            message: root.message
            visible: root.message !== undefined && root.message !== null
        }

        StackLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            currentIndex: root.message && root.message.is_html === true ? 0 : 1

            WebEngineView {
                id: webView
                // HTML mail is untrusted; no JS, no local/content access.
                settings.javascriptEnabled: false
                settings.localContentCanAccessRemoteUrls: false
                settings.localContentCanAccessFileUrls: false
                settings.pluginsEnabled: false
                Component.onCompleted: root.renderDocument()

                onNavigationRequested: function (request) {
                    var url = request.url.toString();
                    if (url === "" || url.indexOf("about:") === 0) {
                        request.accept();
                        return;
                    }
                    request.reject();
                    if (request.navigationType === 0)
                        root.openExamineDialog(url);
                }
            }

            ScrollView {
                id: scroll
                contentWidth: availableWidth

                ColumnLayout {
                    width: scroll.availableWidth
                    spacing: Theme.sm

                    SelectableText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: root.message ? root.message.body_text || "" : ""
                    }
                }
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

    AppDialog {
        id: linkDialog
        title: qsTr("Examine link")
        modal: true
        preferredWidth: 480
        preferredHeight: 300
        property string url: ""
        readonly property var info: root.linkInfo(linkDialog.url)

        contentItem: ColumnLayout {
            spacing: Theme.xs
            EmlLinkField {
                Layout.fillWidth: true
                label: qsTr("Address")
                value: linkDialog.url
            }
            EmlLinkField {
                Layout.fillWidth: true
                label: qsTr("Scheme")
                value: linkDialog.info.scheme || ""
            }
            EmlLinkField {
                Layout.fillWidth: true
                label: qsTr("Domain")
                value: linkDialog.info.host || ""
            }
            EmlLinkField {
                Layout.fillWidth: true
                label: qsTr("Path")
                value: linkDialog.info.path || ""
            }
            Label {
                Layout.fillWidth: true
                visible: linkDialog.info.safe !== true
                text: qsTr("Link blocked")
                color: Theme.danger
            }
        }

        footer: RowLayout {
            spacing: Theme.sm
            Item {
                Layout.fillWidth: true
            }
            AppButton {
                visible: linkDialog.info.safe === true
                text: qsTr("Open in browser")
                onClicked: {
                    Qt.openUrlExternally(linkDialog.url);
                    linkDialog.close();
                }
            }
            AppButton {
                text: qsTr("Copy")
                onClicked: root.copyText(linkDialog.url)
            }
            AppButton {
                text: qsTr("Close")
                onClicked: linkDialog.close()
            }
        }
    }

    TextEdit {
        id: clipboardHelper
        visible: false
    }
}