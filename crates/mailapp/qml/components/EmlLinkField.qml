import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Mailclient

// One labeled value in an EML header or link-examination dialog.
ColumnLayout {
    id: fieldRoot

    property string label: ""
    property string value: ""
    spacing: Theme.xs
    visible: value !== ""

    Label {
        Layout.fillWidth: true
        text: fieldRoot.label
        color: Theme.textMuted
        font.pixelSize: Theme.fontSmall
    }

    SelectableText {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        text: fieldRoot.value
    }
}
