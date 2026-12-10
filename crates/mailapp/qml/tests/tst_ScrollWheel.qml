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
        model: 80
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
        ScrollWheel {
            id: listWheel
        }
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
            id: boxWheel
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
            id: textWheel
            flickable: textScroll.contentItem as Flickable
        }
    }

    TestCase {
        name: "ScrollWheel"
        when: windowShown

        function resetWheel(w) {
            w._wheelLastMs = 0;
            w._wheelBoost = 1.0;
            w._wheelDir = 0;
            w._padVelocity = 0;
            w._padLastMs = 0;
        }

        function init() {
            listView.cancelFlick();
            listView.contentY = listView.originY;
            resetWheel(listWheel);
            var sf = scrollBox.contentItem as Flickable;
            if (sf) {
                sf.cancelFlick();
                sf.contentY = sf.originY;
            }
            resetWheel(boxWheel);
            var tf = textScroll.contentItem as Flickable;
            if (tf) {
                tf.cancelFlick();
                tf.contentY = tf.originY;
            }
            resetWheel(textWheel);
        }

        function test_listview_single_notch_exact_step_without_double_scroll() {
            var step = Math.round(listWheel.wheelStep * Theme.uiScale);
            compare(listView.contentY, 0);
            mouseWheel(listView, 60, 60, 0, -120);
            compare(listView.contentY, step);
            // Reversing direction resets boost back to 1x.
            mouseWheel(listView, 60, 60, 0, 120);
            compare(listView.contentY, 0);
        }

        function test_listview_rapid_spin_accelerates() {
            var step = Math.round(listWheel.wheelStep * Theme.uiScale);
            mouseWheel(listView, 60, 60, 0, -120);
            compare(listView.contentY, step);
            // Immediate second notch in same direction boosts past 1x.
            mouseWheel(listView, 60, 60, 0, -120);
            verify(listView.contentY > step * 2, "rapid spin should accelerate: contentY=" + listView.contentY);
        }

        function test_listview_clamps_to_bounds() {
            mouseWheel(listView, 60, 60, 0, 120);
            compare(listView.contentY, 0);
            for (var i = 0; i < 30; i++)
                mouseWheel(listView, 60, 60, 0, -120);
            compare(listView.contentY, listView.contentHeight - listView.height);
        }

        function test_touchpad_kinetic_flick_glides_downward() {
            compare(listView.contentY, 0);
            listWheel.launchFlick(2400);
            tryVerify(() => listView.contentY > 100, 500, "kinetic flick must advance contentY, got "
            + listView.contentY);
            listView.cancelFlick();
        }

        function test_scrollview_wheel_scrolls_exact_step() {
            var sf = scrollBox.contentItem as Flickable;
            verify(sf !== null);
            compare(sf.contentY, 0);
            mouseWheel(scrollBox, 60, 60, 0, -120);
            compare(sf.contentY, Math.round(boxWheel.wheelStep * Theme.uiScale));
        }

        function test_textarea_scrollview_wheel_scrolls_exact_step() {
            var tf = textScroll.contentItem as Flickable;
            verify(tf !== null);
            verify(tf.contentHeight > textScroll.height);
            compare(tf.contentY, 0);
            mouseWheel(textScroll, 60, 50, 0, -120);
            compare(tf.contentY, Math.round(textWheel.wheelStep * Theme.uiScale));
        }
    }
}
