import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtTest

import Mailclient
import "../components"

Item {
    id: harness
    width: 360
    height: 300

    ListView {
        id: listView
        x: 0
        y: 0
        width: 180
        height: 200
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: 40
        delegate: Rectangle {
            required property int index
            width: listView.width
            height: 40
            color: index % 2 === 0 ? Theme.bg : Theme.bgAlt
            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
            }
            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: "Row " + parent.index
            }
        }
        ScrollWheel {}
    }

    ScrollView {
        id: scrollBox
        x: 180
        y: 0
        width: 180
        height: 200
        clip: true

        ColumnLayout {
            width: scrollBox.availableWidth
            spacing: 8
            Repeater {
                model: 30
                Label {
                    required property int index
                    text: "Item " + index
                    height: 30
                }
            }
        }

        ScrollWheel {
            flickable: scrollBox.contentItem as Flickable
        }
    }

    ScrollView {
        id: textScroll
        x: 0
        y: 200
        width: 180
        height: 100
        clip: true

        TextArea {
            id: textArea
            width: textScroll.availableWidth
            readOnly: true
            wrapMode: TextArea.Wrap
            text: {
                var lines = [];
                for (var i = 0; i < 40; i++)
                    lines.push("Line " + i);
                return lines.join("\n");
            }
        }

        ScrollWheel {
            flickable: textScroll.contentItem as Flickable
        }
    }

    TestCase {
        name: "ScrollWheel"
        when: windowShown

        function init() {
            listView.contentY = listView.originY;
            var sf = scrollBox.contentItem as Flickable;
            if (sf)
                sf.contentY = sf.originY;
            var tf = textScroll.contentItem as Flickable;
            if (tf)
                tf.contentY = tf.originY;
        }

        function test_listview_wheel_scrolls_exact_step_without_double_scroll() {
            compare(listView.contentY, 0);
            mouseWheel(listView, 60, 60, 0, -120);
            compare(listView.contentY, Math.round(100 * Theme.uiScale));
            // Wheel near bottom after scrolling deep into the list.
            for (var i = 0; i < 8; i++)
                mouseWheel(listView, 60, 180, 0, -120);
            compare(listView.contentY, Math.round(900 * Theme.uiScale));
            // Scroll back up cleanly.
            mouseWheel(listView, 60, 180, 0, 120);
            compare(listView.contentY, Math.round(800 * Theme.uiScale));
        }

        function test_listview_clamps_to_bounds() {
            mouseWheel(listView, 60, 60, 0, 120);
            compare(listView.contentY, 0);
            for (var i = 0; i < 30; i++)
                mouseWheel(listView, 60, 60, 0, -120);
            compare(listView.contentY, listView.contentHeight - listView.height);
        }

        function test_scrollview_wheel_scrolls_exact_step() {
            var sf = scrollBox.contentItem as Flickable;
            verify(sf !== null);
            compare(sf.contentY, 0);
            mouseWheel(scrollBox, 60, 60, 0, -120);
            compare(sf.contentY, Math.round(100 * Theme.uiScale));
        }

        function test_textarea_scrollview_wheel_scrolls_exact_step() {
            var tf = textScroll.contentItem as Flickable;
            verify(tf !== null);
            verify(tf.contentHeight > textScroll.height);
            compare(tf.contentY, 0);
            mouseWheel(textScroll, 60, 50, 0, -120);
            compare(tf.contentY, Math.round(100 * Theme.uiScale));
        }
    }
}
