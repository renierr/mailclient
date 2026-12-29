import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Mailclient
import "components"

// Folder/account sidebar. Expects `folders` ListModel with
// {id, name, role, unread, subscribed, count, depth, leaf, always_visible}.
// Only subscribed (visible) folders are listed — the rest live in the
// Folders manager. The fold itself lives in the core
// (`mailcore::feed::sidebar_rows`, via `backend.sidebar_rows_json`):
// parents collapse (default closed), well-known folders always show, and a
// collapsed parent aggregates its hidden children's counts so no unread
// pill disappears with them. This file only paints the returned rows.
Rectangle {
    id: root

    property var folders
    property var accounts
    property string currentFolder: ""
    property string currentEmail: ""
    property int currentAccountId: -1
    // The Rust bridge, for the folded rows. Main.qml passes it through.
    property var backend
    // The account's outbox counts (`outbox_status_json`) and whether the
    // Outbox pane is the one open. The entry shows while anything waits or
    // the pane is open.
    property var outboxStatus: ({})
    property bool outboxCurrent: false
    property var combinedCounts: ({})
    property bool combinedCurrent: false

    signal folderSelected(string path)
    signal accountSelected(int id)
    signal outboxSelected
    signal combinedSelected

    // Visible subset of `folders` (subscribed !== false). Kept as its own
    // model so hiding a folder never destroys the full feed the manager
    // dialog reads — same in-place update discipline as ModelSync.
    ListModel {
        id: shown
    }

    // Expanded parents, by folder id. In-memory: every launch starts
    // collapsed (default closed).
    property var expandedById: ({})

    function refreshShown() {
        var byId = {};
        if (root.folders) {
            for (var i = 0; i < root.folders.count; i++) {
                var f = root.folders.get(i);
                if (f.subscribed === false)
                    continue;
                byId[f.id] = {
                    name: f.name,
                    role: f.role,
                    depth: f.depth !== undefined ? f.depth : 0,
                    leaf: f.leaf !== undefined && f.leaf !== "" ? f.leaf : f.name
                };
            }
        }
        var expanded = [];
        for (var key in root.expandedById) {
            if (root.expandedById[key] === true)
                expanded.push(parseInt(key, 10));
        }
        var coreRows = [];
        if (root.backend && root.currentAccountId >= 0)
            coreRows = FeedJson.parse(root.backend.sidebar_rows_json(root.currentAccountId, JSON.stringify(expanded)),
                                      []);
        var rows = [];
        for (var k = 0; k < coreRows.length; k++) {
            var r = coreRows[k];
            var paint = byId[r.id];
            if (paint === undefined)
                continue;
            rows.push({
                          id: r.id,
                          name: paint.name,
                          role: paint.role,
                          depth: paint.depth,
                          leaf: paint.leaf,
                          collapsible: r.collapsible === true,
                          expanded: r.expanded === true,
                          aggUnread: r.unread,
                          aggTotal: r.total
                      });
        }
        ModelSync.sync(shown, rows, "name");
    }

    function toggleFolder(id) {
        var map = root.expandedById;
        if (map[id] === true)
            delete map[id];
        else
            map[id] = true;
        root.expandedById = map;
        root.refreshShown();
    }

    onFoldersChanged: root.refreshShown()
    onCurrentAccountIdChanged: root.refreshShown()

    // Switching account or folder rebuilds the models these delegates and the
    // account popup are built from, so the emit is deferred out of the click
    // handler (see MessageList.emitLater for the crash this avoids).
    function emitLater(sig, arg) {
        if (arg === undefined)
            Qt.callLater(sig);
        else
            Qt.callLater(sig, arg);
    }

    color: Theme.bgAlt

    Rectangle {
        anchors.right: parent.right
        width: 1
        height: parent.height
        color: Theme.border
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Account chip: shows who you are and switches between accounts.
        // Adding and managing accounts live in the toolbar's Accounts entry.
        ItemDelegate {
            id: accountChip
            objectName: "accountChip"
            readonly property bool canSwitch: !!root.accounts && root.accounts.count > 1
            // The current account's feed row, for its badge.
            readonly property var currentAccount: {
                var n = root.accounts ? root.accounts.count : 0;
                for (var i = 0; i < n; i++) {
                    if (root.accounts.get(i).email === root.currentEmail)
                        return root.accounts.get(i);
                }
                return null;
            }
            Layout.fillWidth: true
            Layout.margins: Theme.sm
            implicitHeight: Math.max(48, implicitContentHeight + 2 * Theme.sm)
            Layout.minimumHeight: implicitHeight
            hoverEnabled: canSwitch
            onClicked: {
                if (canSwitch)
                    accountMenu.popup();
            }

            background: Rectangle {
                radius: Theme.radius
                color: accountChip.hovered ? Theme.hover : "transparent"
                border.width: 1
                border.color: Theme.border
            }

            contentItem: RowLayout {
                spacing: Theme.sm
                Avatar {
                    implicitWidth: Math.round(28 * Theme.uiScale)
                    implicitHeight: Math.round(28 * Theme.uiScale)
                    badge: accountChip.currentAccount
                }
                ColumnLayout {
                    spacing: 0
                    Layout.fillWidth: true
                    Label {
                        text: root.currentEmail === "" ? qsTr("No account") : root.currentEmail
                        color: Theme.text
                        font.pixelSize: Theme.fontSmall
                        font.bold: true
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                    Label {
                        visible: accountChip.canSwitch
                        text: qsTr("%1 accounts — switch").arg(root.accounts ? root.accounts.count : 0)
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontTiny
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                }
                Label {
                    visible: accountChip.canSwitch
                    text: Icons.expandMore
                    font.family: Icons.fontFamily
                    font.pixelSize: Theme.fontSmall
                    color: Theme.textMuted
                }
            }

            AppMenu {
                id: accountMenu
                Repeater {
                    model: root.accounts
                    AppMenuItem {
                        required property var model
                        glyph: model.id === root.currentAccountId ? Icons.currentDot : ""
                        label: model.email
                        onTriggered: root.emitLater(root.accountSelected, model.id)
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.md
            Layout.rightMargin: Theme.sm
            Layout.topMargin: Theme.sm
            Layout.bottomMargin: Theme.xs
            spacing: Theme.xs

            Label {
                Layout.fillWidth: true
                text: qsTr("FOLDERS")
                color: Theme.textMuted
                font.pixelSize: Theme.fontTiny
                font.bold: true
                font.letterSpacing: 1
            }
        }

        ItemDelegate {
            id: combinedRow
            Layout.fillWidth: true
            Layout.preferredHeight: Theme.rowHeight
            visible: (root.combinedCounts.accounts || 0) >= 2 || root.combinedCurrent
            onClicked: root.emitLater(root.combinedSelected)
            Accessible.name: qsTr("Combined Inbox: %1 unread").arg(root.combinedCounts.unread || 0)
            background: Rectangle {
                anchors.fill: parent
                anchors.leftMargin: Theme.sm
                anchors.rightMargin: Theme.sm
                radius: Theme.radius
                color: root.combinedCurrent ? Theme.selected : combinedRow.hovered ? Theme.hover : "transparent"
            }
            contentItem: RowLayout {
                spacing: Theme.sm
                Label {
                    text: Icons.inbox
                    font.family: Icons.fontFamily
                    font.pixelSize: Theme.fontBase
                }
                Label {
                    Layout.fillWidth: true
                    text: qsTr("Combined Inbox")
                    elide: Text.ElideRight
                    color: root.combinedCurrent ? Theme.accent : Theme.text
                    font.pixelSize: Theme.fontBase
                }
                Label {
                    text: root.combinedCounts.unread || 0
                    visible: (root.combinedCounts.unread || 0) > 0
                    color: Theme.textMuted
                }
            }
        }

        ListView {
            id: folderList
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            model: shown
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {
                policy: ScrollBar.AsNeeded
            }
            ScrollWheel {}

            delegate: ItemDelegate {
                id: folderRow
                width: folderList.width
                height: Theme.rowHeight

                required property var model
                readonly property bool current: !root.outboxCurrent && !root.combinedCurrent && folderRow.model.name
                                                === root.currentFolder

                onClicked: root.emitLater(root.folderSelected, folderRow.model.name)
                ToolTip.visible: folderRow.hovered
                ToolTip.text: qsTr("%1 total · %2 unread").arg(folderRow.model.aggTotal || 0).arg(
                                  folderRow.model.aggUnread)
                // Padding, not anchors: a control's contentItem is sized by
                // the control, so anchor margins inside it are ignored.
                // Indent follows the hierarchy depth, the way MoveTo does.
                leftPadding: Theme.md + Theme.sm + (folderRow.model.depth || 0) * 16
                rightPadding: Theme.md + Theme.sm

                background: Rectangle {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.sm
                    anchors.rightMargin: Theme.sm
                    radius: Theme.radius
                    color: folderRow.current ? Theme.selected : folderRow.hovered ? Theme.hover : "transparent"
                }

                contentItem: RowLayout {
                    spacing: Theme.sm

                    Label {
                        text: {
                            switch (folderRow.model.role) {
                            case "inbox":
                                return Icons.inbox;
                            case "drafts":
                                return Icons.drafts;
                            case "sent":
                                return Icons.send;
                            case "archive":
                                return Icons.archive;
                            case "junk":
                                return Icons.block;
                            case "trash":
                                return Icons.trash;
                            default:
                                return Icons.folder;
                            }
                        }
                        font.family: Icons.fontFamily
                        font.pixelSize: Theme.fontBase
                    }
                    Label {
                        text: folderRow.model.leaf
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        color: folderRow.current ? Theme.accent : Theme.text
                        font.pixelSize: Theme.fontBase
                        font.bold: (folderRow.model.aggUnread || 0) > 0
                    }
                    // Total cached, muted — with the unread pill next to it
                    // the row reads as "3 unread of 128". Both aggregate
                    // hidden children's counts while collapsed.
                    Label {
                        visible: (folderRow.model.aggTotal || 0) > 0
                        text: folderRow.model.aggTotal
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                    }
                    // Unread count as a pill, the way mail clients do it.
                    Rectangle {
                        visible: (folderRow.model.aggUnread || 0) > 0
                        implicitWidth: Math.max(Math.round(20 * Theme.uiScale), unreadLabel.implicitWidth + Theme.sm)
                        implicitHeight: Math.round(18 * Theme.uiScale)
                        radius: Math.round(9 * Theme.uiScale)
                        color: folderRow.current ? Theme.accent : Theme.border
                        Label {
                            id: unreadLabel
                            anchors.centerIn: parent
                            text: folderRow.model.aggUnread
                            color: folderRow.current ? Theme.accentText : Theme.textMuted
                            font.pixelSize: Theme.fontTiny
                            font.bold: true
                        }
                    }
                    // Collapse chevron last, so the label edge never moves
                    // whether a row has children or not. Rows without
                    // children hold the same slot, keeping pills aligned.
                    Item {
                        visible: folderRow.model.collapsible !== true
                        Layout.preferredWidth: Theme.miniButton
                        Layout.preferredHeight: 1
                    }
                    IconButton {
                        visible: folderRow.model.collapsible === true
                        Layout.preferredWidth: Theme.miniButton
                        Layout.preferredHeight: Theme.miniButton
                        text: folderRow.model.expanded === true ? Icons.expandLess : Icons.expandMore
                        iconFont: true
                        fontSize: Theme.fontSmall
                        tooltip: folderRow.model.expanded === true ? qsTr("Collapse subfolders") : qsTr(
                                                                         "Expand subfolders")
                        onClicked: root.toggleFolder(folderRow.model.id)
                    }
                }
            }
        }

        // The outbox as a virtual folder, pinned under the real ones: mail
        // waiting on this device (scheduled, queued, retrying, failed).
        ItemDelegate {
            id: outboxRow
            Layout.fillWidth: true
            Layout.preferredHeight: Theme.rowHeight
            visible: root.outboxCurrent || (root.outboxStatus.pending || 0) > 0
            leftPadding: Theme.md + Theme.sm
            rightPadding: Theme.md + Theme.sm
            onClicked: root.emitLater(root.outboxSelected)
            ToolTip.visible: outboxRow.hovered
            ToolTip.text: root.outboxStatus.label || qsTr("Outbox")
            Accessible.name: qsTr("Outbox: %1").arg(root.outboxStatus.label || qsTr("empty"))

            readonly property bool failed: root.outboxStatus.has_failures === true

            background: Rectangle {
                anchors.fill: parent
                anchors.leftMargin: Theme.sm
                anchors.rightMargin: Theme.sm
                radius: Theme.radius
                color: root.outboxCurrent ? Theme.selected : outboxRow.hovered ? Theme.hover : "transparent"
            }

            contentItem: RowLayout {
                spacing: Theme.sm
                Label {
                    text: Icons.outbox
                    color: outboxRow.failed ? Theme.danger : Theme.text
                    font.family: Icons.fontFamily
                    font.pixelSize: Theme.fontBase
                }
                Label {
                    Layout.fillWidth: true
                    text: qsTr("Outbox")
                    elide: Text.ElideRight
                    color: outboxRow.failed ? Theme.danger : root.outboxCurrent ? Theme.accent : Theme.text
                    font.pixelSize: Theme.fontBase
                    font.bold: outboxRow.failed
                }
                Rectangle {
                    visible: (root.outboxStatus.pending || 0) > 0
                    implicitWidth: Math.max(Math.round(20 * Theme.uiScale), outboxCount.implicitWidth + Theme.sm)
                    implicitHeight: Math.round(18 * Theme.uiScale)
                    radius: Math.round(9 * Theme.uiScale)
                    color: outboxRow.failed ? Theme.danger : Theme.border
                    Label {
                        id: outboxCount
                        anchors.centerIn: parent
                        text: root.outboxStatus.pending || 0
                        color: outboxRow.failed ? Theme.accentText : Theme.textMuted
                        font.pixelSize: Theme.fontTiny
                        font.bold: true
                    }
                }
                Item {
                    Layout.preferredWidth: Theme.miniButton
                    Layout.preferredHeight: 1
                }
            }
        }

        // No folders yet: say what to do about it.
        Label {
            Layout.fillWidth: true
            Layout.margins: Theme.md
            visible: shown.count === 0
            text: root.currentEmail === "" ? qsTr("Add an account to begin.") : qsTr(
                                                 "No folders yet — press ⟳ to sync.")
            color: Theme.textMuted
            font.pixelSize: Theme.fontSmall
            wrapMode: Text.Wrap
        }
    }
}
