import QtQuick

import Mailclient

// Responsive mouse-wheel and touchpad scrolling for any Flickable, ListView,
// or ScrollView. Qt Quick's built-in Flickable wheel handling is sluggish on
// Wayland (mice may report small pixelDelta, and Flickable's wheel flicking
// damps both mouse and touchpad input). Matches Chromium's ~100px/notch for
// mice (scaled by Theme.uiScale) while keeping direct 1:1 pixel scrolling on
// touchpads.
WheelHandler {
    id: handler

    // Target Flickable: works directly inside ScrollView (parent is the
    // internal Flickable), Flickable (parent is contentItem, grandparent is
    // the Flickable), or with an explicit `flickable:` binding.
    property Flickable flickable: (parent as Flickable) || (parent ? (parent.parent as Flickable) : null)
    // Pixels per standard 120-unit mouse wheel notch (before Theme.uiScale).
    property int wheelStep: 100

    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
    // Block the Flickable's built-in wheelEvent so it never double-scrolls.
    blocking: true
    // Drive contentY ourselves instead of mutating target.x/y.
    target: null

    function scrollBy(dy) {
        var f = handler.flickable;
        if (!f)
            return;
        if (f.flicking)
            f.cancelFlick();
        var minY = f.originY;
        var maxY = minY + Math.max(0, f.contentHeight - f.height);
        f.contentY = Math.max(minY, Math.min(maxY, f.contentY + dy));
    }

    onWheel: event => {
        var step = 0;
        if (event.pixelDelta.y !== 0 && event.device && event.device.type === InputDevice.TouchPad)
            step = -event.pixelDelta.y;
        else if (event.angleDelta.y !== 0)
            step = -(event.angleDelta.y / 120.0) * Math.round(handler.wheelStep * Theme.uiScale);
        else if (event.pixelDelta.y !== 0)
            step = -event.pixelDelta.y;
        if (step === 0) {
            event.accepted = false;
            return;
        }
        handler.scrollBy(step);
    }
}
