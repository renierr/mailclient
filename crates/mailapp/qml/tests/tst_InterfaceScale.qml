import QtQuick
import QtTest

import Mailclient
import ".." as Panes
import "../components"

Item {
    width: 360
    height: 320

    AppComboBox {
        id: picker
        width: 170
        model: ["100%", "190%", "250%"]
        currentIndex: 2
    }

    ListModel {
        id: accountsModel
        ListElement {
            email: "a@example.invalid"
        }
        ListElement {
            email: "b@example.invalid"
        }
    }

    Panes.Sidebar {
        id: sidebar
        width: 316
        height: 600
        accounts: accountsModel
        currentEmail: "a@example.invalid"
    }

    Panes.MessageList {
        id: messagesPane
        width: 456
        height: 600
        folderName: "INBOX"
    }

    TestCase {
        name: "InterfaceScale"
        when: windowShown

        function cleanup() {
            Theme.uiScale = 1;
        }

        function test_preview_and_panes() {
            Theme.uiScale = 1.5;
            compare(Theme.paneScale, 1);
            const preview = Theme.baseFontAt(1.9);
            compare(preview, 25);
            compare(Theme.fontBase, 20);
            Theme.uiScale = 1.9;
            compare(Theme.fontBase, preview);
            verify(Theme.paneScale > 1);
        }

        function test_scale_picker_fits_at_maximum() {
            Theme.uiScale = 2.5;
            tryCompare(picker, "height", 80);
            compare(picker.displayText, "250%");
            const label = picker.contentItem as Text;
            verify(!label.truncated);
            verify(label.contentHeight <= picker.availableHeight);
        }

        function test_large_headers_fit() {
            const chip = findChild(sidebar, "accountChip");
            const bar = findChild(messagesPane, "messageListHeader");
            for (const scale of [1, 1.9, 2.5]) {
                Theme.uiScale = scale;
                tryVerify(() => chip.height >= chip.implicitContentHeight);
                tryVerify(() => bar.height >= Theme.controlHeight);
            }
        }

        function test_reader_zoom_preserves_overlay_size() {
            const css = Theme.readerCss(2.5);
            verify(css.includes("body{zoom:2.5}"));
            verify(css.includes("#mc-top{zoom:0.4}"));
        }

        function test_wide_panes_share_spare_width() {
            Theme.uiScale = 1;
            compare(Theme.folderPaneWidth(1100), 250);
            compare(Theme.messagePaneWidth(1100), 360);
            Theme.uiScale = 1.9;
            compare(Theme.folderPaneWidth(1300), 317);
            compare(Theme.messagePaneWidth(1300), 456);
            compare(Theme.folderPaneWidth(3440), 443);
            compare(Theme.messagePaneWidth(3440), 836);
            compare(Theme.folderPaneWidth(6000), 443);
            compare(Theme.messagePaneWidth(6000), 836);
        }
    }
}
