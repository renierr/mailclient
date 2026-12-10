import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Mailclient

// Shows a link's full URL (selectable) plus its parsed scheme/host/path, so a
// suspicious link can be inspected before opening it. `info` is
// `mailcore::html::link_info` as parsed JSON; only a link it calls safe
// offers "Open in browser".
Dialog {
    id: dialog

    property string url: ""
    property var info: ({})

    signal copyRequested(string url)

    title: qsTr("Examine link")
    modal: true
    anchors.centerIn: parent
    width: Math.min(parent ? parent.width - 80 : 480, 480)
    padding: Theme.lg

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
            visible: dialog.info.safe === true
            text: qsTr("Open in browser")
            onClicked: {
                Qt.openUrlExternally(dialog.url);
                dialog.close();
            }
        }
        AppButton {
            Layout.bottomMargin: Theme.md
            text: qsTr("Copy")
            onClicked: dialog.copyRequested(dialog.url)
        }
        AppButton {
            Layout.rightMargin: Theme.lg
            Layout.bottomMargin: Theme.md
            text: qsTr("Close")
            onClicked: dialog.close()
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
            text: dialog.url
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
            text: dialog.info.scheme || "—"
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
            text: dialog.info.host || "—"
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
            text: dialog.info.path || "—"
            color: Theme.text
            font.pixelSize: Theme.fontSmall
            wrapMode: Text.WrapAnywhere
            textFormat: Text.PlainText
        }
        Label {
            Layout.fillWidth: true
            visible: dialog.info.safe !== true
            text: qsTr("This link cannot be opened from the app.")
            color: Theme.danger
            font.pixelSize: Theme.fontSmall
            wrapMode: Text.Wrap
        }
    }
}
