import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Mailclient

// Header and attachment listing for a standalone EML.
ColumnLayout {
    id: headerRoot

    property var message
    spacing: Theme.sm

    SelectableText {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        text: headerRoot.message ? headerRoot.message.subject || qsTr("(no subject)") : ""
        font.bold: true
        font.pixelSize: Theme.fontMedium
    }
    EmlLinkField {
        Layout.fillWidth: true
        label: qsTr("From")
        value: headerRoot.message ? headerRoot.message.from_display || headerRoot.message.from || "" : ""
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

    // Attachments inside the EML are shown as metadata; inner files are not
    // extracted or opened by this standalone reader.
    Label {
        Layout.fillWidth: true
        visible: headerRoot.message && headerRoot.message.attachments && headerRoot.message.attachments.length > 0
        text: headerRoot.message && headerRoot.message.attachments ?
              qsTr("%1 attachment(s) inside").arg(headerRoot.message.attachments.length) : ""
        color: Theme.textMuted
    }
    Repeater {
        model: headerRoot.message && headerRoot.message.attachments ? headerRoot.message.attachments : []
        delegate: Label {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            required property var modelData
            text: modelData.display_name + (modelData.size_text ? " · " + modelData.size_text : "")
            color: Theme.textMuted
            elide: Text.ElideRight
        }
    }
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: 1
        color: Theme.border
    }
}
