import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Mailclient

// Header and attachment listing for a standalone EML (`mailcore::eml`).
ColumnLayout {
    id: headerRoot

    property var message

    // Save the listed attachment `attachment` (one `attachments` entry).
    signal saveRequested(var attachment)

    spacing: Theme.sm

    SelectableText {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        text: headerRoot.message ? headerRoot.message.subject : ""
        font.bold: true
        font.pixelSize: Theme.fontMedium
    }
    EmlLinkField {
        Layout.fillWidth: true
        label: qsTr("From")
        value: headerRoot.message ? headerRoot.message.from_display || "" : ""
    }
    EmlLinkField {
        Layout.fillWidth: true
        label: qsTr("To")
        value: headerRoot.message ? headerRoot.message.to || "" : ""
    }
    EmlLinkField {
        Layout.fillWidth: true
        label: qsTr("Cc")
        value: headerRoot.message ? headerRoot.message.cc || "" : ""
    }
    EmlLinkField {
        Layout.fillWidth: true
        label: qsTr("Bcc")
        value: headerRoot.message ? headerRoot.message.bcc || "" : ""
    }
    EmlLinkField {
        Layout.fillWidth: true
        label: qsTr("Reply-To")
        value: headerRoot.message ? headerRoot.message.reply_to || "" : ""
    }
    EmlLinkField {
        Layout.fillWidth: true
        label: qsTr("Date")
        value: headerRoot.message ? headerRoot.message.date || "" : ""
    }
    EmlLinkField {
        Layout.fillWidth: true
        label: qsTr("Message-ID")
        value: headerRoot.message ? headerRoot.message.message_id || "" : ""
    }

    Label {
        Layout.fillWidth: true
        visible: headerRoot.message && headerRoot.message.attachments && headerRoot.message.attachments.length > 0
        text: headerRoot.message && headerRoot.message.attachments ? qsTr("%n attachment(s) inside", "",
                                                                          headerRoot.message.attachments.length) : ""
        color: Theme.textMuted
    }
    Repeater {
        model: headerRoot.message && headerRoot.message.attachments ? headerRoot.message.attachments : []
        delegate: RowLayout {
            id: attachmentRow
            required property var modelData
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            spacing: Theme.sm

            Label {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                text: attachmentRow.modelData.display_name + (attachmentRow.modelData.size_text ? " · "
                                                                                                  + attachmentRow.modelData.size_text :
                                                                                                  "")
                color: Theme.textMuted
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }
            AppButton {
                text: qsTr("Save…")
                onClicked: headerRoot.saveRequested(attachmentRow.modelData)
            }
        }
    }
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: 1
        color: Theme.border
    }
}
