import QtQuick
import QtQuick.Controls
import QtTest

import Mailclient
import "../components"

Item {
    id: harness
    width: 360
    height: 220

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: headerOverlay.height + body.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        interactive: false

        function scrollBy(dy) {
            var maxY = Math.max(0, flick.contentHeight - flick.height);
            flick.contentY = Math.max(0, Math.min(maxY, flick.contentY + dy));
        }

        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => {
                var step = 0;
                if (event.pixelDelta.y !== 0 && event.device && event.device.type === InputDevice.TouchPad)
                    step = -event.pixelDelta.y;
                else if (event.angleDelta.y !== 0)
                    step = -(event.angleDelta.y / 120.0) * Math.round(100 * Theme.uiScale);
                else if (event.pixelDelta.y !== 0)
                    step = -event.pixelDelta.y;
                if (step !== 0)
                    flick.scrollBy(step);
            }
        }

        Timer {
            id: autoScroll
            interval: 16
            repeat: true
            running: dragObserver.active
            onTriggered: {
                var tr = dragObserver.translation;
                if (Math.abs(tr.x) < 4 && Math.abs(tr.y) < 4 && body.selectedText.length === 0)
                    return;
                var scene = dragObserver.point.scenePosition;
                var vp = flick.mapFromItem(null, scene.x, scene.y);
                var edge = 28;
                var dy = 0;
                if (vp.y > flick.height - edge)
                    dy = Math.min(36, Math.max(4, (vp.y - (flick.height - edge)) * 0.35));
                else if (vp.y < edge)
                    dy = -Math.min(36, Math.max(4, (edge - vp.y) * 0.35));
                if (dy === 0)
                    return;
                var before = flick.contentY;
                flick.scrollBy(dy);
                if (flick.contentY === before)
                    return;
                var tp = body.mapFromItem(null, scene.x, scene.y);
                var cx = Math.max(0, Math.min(body.width, tp.x));
                var cy = Math.max(0, Math.min(body.height, tp.y));
                body.moveCursorSelection(body.positionAt(cx, cy), TextEdit.SelectCharacters);
            }
        }

        SelectableText {
            id: body
            y: headerOverlay.height
            width: flick.width
            leftPadding: 16
            rightPadding: 16
            topPadding: 16
            bottomPadding: 16
            copyAllWhenUnselected: false
            text: {
                var lines = [];
                for (var i = 1; i <= 40; i++)
                    lines.push("Line " + i + " — selectable plain text body content.");
                return lines.join("\n");
            }

            PointHandler {
                id: dragObserver
                acceptedButtons: Qt.LeftButton
                target: null
                grabPermissions: PointerHandler.TakeOverForbidden
            }
        }
    }

    // Mirrors MessageView's headerBlock overlay above plainFlick.
    Rectangle {
        id: headerOverlay
        y: -flick.contentY
        width: harness.width
        height: subjectField.implicitHeight + 16
        color: Theme.bg

        SelectableText {
            id: subjectField
            x: 16
            y: 8
            width: headerOverlay.width - 32
            text: "Test Subject Line"
        }
    }

    TestCase {
        name: "SelectableText"
        when: windowShown

        function init() {
            flick.contentY = 0;
            body.deselect();
            subjectField.deselect();
        }

        function test_subject_is_selectable() {
            subjectField.selectAll();
            compare(subjectField.selectedText, "Test Subject Line");
        }

        function test_wheel_over_subject_scrolls_body() {
            compare(flick.contentY, 0);
            mouseWheel(subjectField, 20, 8, 0, -120);
            compare(flick.contentY, Math.round(100 * Theme.uiScale));
        }

        function test_wheel_scrolls_crisp_step() {
            compare(flick.contentY, 0);
            mouseWheel(flick, 100, 100, 0, -120);
            compare(flick.contentY, Math.round(100 * Theme.uiScale));
        }

        function test_drag_past_bottom_autoscrolls_and_extends_selection() {
            verify(flick.contentHeight > flick.height * 2, "content must overflow viewport");
            // Press on line 1 (just below headerOverlay) and drag past viewport bottom.
            var startY = headerOverlay.height + 24;
            mousePress(flick, 24, startY, Qt.LeftButton);
            mouseMove(flick, 120, flick.height - 4);
            var initialSelection = body.selectedText;
            verify(dragObserver.active, "PointHandler must observe left-drag alongside TextEdit selection");
            tryVerify(() => flick.contentY > 250, 800,
            "autoScroll should scroll down while dragging past bottom edge, contentY=" + flick.contentY);
            var scrolledSelection = body.selectedText;
            verify(scrolledSelection.indexOf("Line 1") >= 0, "selection starts near top");
            verify(scrolledSelection.length > initialSelection.length + 100,
                   "selection should grow as viewport scrolls (" + initialSelection.length + " -> "
                   + scrolledSelection.length + ")");
            mouseRelease(flick, 120, flick.height - 4, Qt.LeftButton);
            verify(!dragObserver.active, "PointHandler must deactivate on release");
        }

        function test_drag_past_top_autoscrolls_upward() {
            flick.scrollBy(300);
            var startContentY = flick.contentY;
            verify(startContentY > 150);
            mousePress(flick, 120, flick.height - 40, Qt.LeftButton);
            mouseMove(flick, 40, 4);
            verify(dragObserver.active, "PointHandler must be active during upward drag");
            tryVerify(() => flick.contentY < startContentY - 100, 800,
            "autoScroll should scroll up while dragging near top edge, contentY=" + flick.contentY + " start="
            + startContentY);
            verify(body.selectedText.length > 100, "upward drag should select text across scrolled lines: "
                   + body.selectedText.length);
            mouseRelease(flick, 40, 4, Qt.LeftButton);
        }

        function test_right_click_keeps_selection_and_opens_menu() {
            body.select(0, 6);
            compare(body.selectedText, "Line 1");
            mouseClick(flick, 30, headerOverlay.height + 24, Qt.RightButton);
            compare(body.selectedText, "Line 1");
            keyClick(Qt.Key_Escape);
        }
    }
}
