import QtQuick
import QtQuick.Controls

import Mailclient

// Read-only selectable plain text with an I-beam hover cursor and a themed
// right-click menu (Copy / Select all). Drop-in replacement for Label where
// users may want to copy values such as subject lines, addresses or plain
// message bodies. Wheel events are left unhandled so parent Flickables and
// WebEngineViews keep scrolling underneath.
TextEdit {
    id: root

    // When true and nothing is selected, right-click "Copy" copies the whole
    // field text — handy on single-value header fields (Subject, From, To).
    property bool copyAllWhenUnselected: true

    readOnly: true
    selectByMouse: true
    selectByKeyboard: true
    textFormat: TextEdit.PlainText
    wrapMode: TextEdit.Wrap
    color: Theme.text
    selectionColor: Theme.accent
    selectedTextColor: Theme.accentText
    // Keep the highlight visible while the right-click menu holds focus.
    persistentSelection: contextMenu.opened

    HoverHandler {
        cursorShape: Qt.IBeamCursor
    }

    TapHandler {
        acceptedButtons: Qt.RightButton
        onTapped: {
            contextMenu.hasSelection = root.selectedText.length > 0;
            contextMenu.popup();
        }
    }

    AppMenu {
        id: contextMenu
        property bool hasSelection: false

        AppMenuItem {
            glyph: Icons.contentCopy
            label: qsTr("Copy")
            enabled: contextMenu.hasSelection || (root.copyAllWhenUnselected && root.text.length > 0)
            onTriggered: {
                if (root.selectedText.length > 0) {
                    root.copy();
                } else if (root.copyAllWhenUnselected && root.text.length > 0) {
                    root.selectAll();
                    root.copy();
                    root.deselect();
                }
            }
        }
        AppMenuItem {
            glyph: Icons.selectAll
            label: qsTr("Select all")
            enabled: root.text.length > 0
            onTriggered: {
                root.forceActiveFocus();
                root.selectAll();
            }
        }
    }
}
