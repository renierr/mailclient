import QtQuick
import QtTest

import Mailclient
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
    }
}
