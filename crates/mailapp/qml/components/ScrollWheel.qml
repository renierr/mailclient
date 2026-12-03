import QtQuick

import Mailclient

// Responsive mouse-wheel and touchpad scrolling for any Flickable, ListView,
// or ScrollView. Qt Quick's built-in Flickable wheel handling is sluggish on
// Wayland (mice may report small pixelDelta, touchpads lack kinetic momentum
// on libinput/Hyprland, and Flickable's default wheel step is tiny).
//
// - Mouse wheel: crisp `wheelStep * Theme.uiScale` per 120-unit notch, with
//   gentle acceleration when spinning rapidly through long lists.
// - Touchpad: scaled direct pixel scrolling while fingers move, plus kinetic
//   `flick()` momentum when fingers lift (`Qt.ScrollEnd`) and instant stop on
//   the next touch (`Qt.ScrollBegin`).
WheelHandler {
    id: handler

    // Target Flickable: works directly inside ScrollView (parent is the
    // internal Flickable), Flickable/ListView (parent is contentItem,
    // grandparent is the Flickable), or with an explicit `flickable:` binding.
    property Flickable flickable: (parent as Flickable) || (parent ? (parent.parent as Flickable) : null)
    // Pixels per standard 120-unit mouse wheel notch (before Theme.uiScale).
    property int wheelStep: 150
    // Multiplier on Wayland/touchpad pixelDelta so a two-finger swipe covers
    // ground like Chromium/native lists rather than creeping pixel by pixel.
    property real touchpadScale: 2.2
    // Kinetic glide cap and deceleration (px/s and px/s^2) after touchpad lift.
    property real maxFlickVelocity: 7000
    property real flickDeceleration: 2200

    // Internal velocity / acceleration state.
    property real _padVelocity: 0
    property double _padLastMs: 0
    property double _wheelLastMs: 0
    property real _wheelBoost: 1.0
    property int _wheelDir: 0

    acceptedDevices: PointerDevice.AllDevices
    // Block the Flickable's built-in wheelEvent so it never double-scrolls.
    blocking: true
    // Drive contentY / flick ourselves instead of mutating target.x/y.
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

    function launchFlick(velocityPxPerSec) {
        var f = handler.flickable;
        if (!f)
            return;
        var v = Math.max(-handler.maxFlickVelocity, Math.min(handler.maxFlickVelocity, velocityPxPerSec));
        if (Math.abs(v) < 150)
            return;
        if (f.maximumFlickVelocity < handler.maxFlickVelocity)
            f.maximumFlickVelocity = handler.maxFlickVelocity;
        f.flickDeceleration = handler.flickDeceleration;
        // Flickable.flick(0, vy) uses negative vy to scroll downward (+contentY).
        f.flick(0, -v);
    }

    onWheel: event => {
        var f = handler.flickable;
        var now = Date.now();
        var isTouchpad = (event.device && event.device.type === InputDevice.TouchPad)
                         || event.phase !== Qt.NoScrollPhase;

        if (isTouchpad) {
            if (event.phase === Qt.ScrollBegin) {
                if (f && f.flicking)
                    f.cancelFlick();
                handler._padVelocity = 0;
                handler._padLastMs = now;
                return;
            }
            if (event.phase === Qt.ScrollEnd) {
                if (now - handler._padLastMs < 100)
                    handler.launchFlick(handler._padVelocity);
                handler._padVelocity = 0;
                handler._padLastMs = 0;
                return;
            }
            var rawPad = 0;
            if (event.pixelDelta.y !== 0)
                rawPad = -event.pixelDelta.y * handler.touchpadScale;
            else if (event.angleDelta.y !== 0)
                rawPad = -(event.angleDelta.y / 120.0) * Math.round(handler.wheelStep * Theme.uiScale);
            if (rawPad === 0) {
                event.accepted = false;
                return;
            }
            if (event.phase === Qt.ScrollMomentum) {
                handler._padVelocity = 0;
                handler.scrollBy(rawPad);
                return;
            }
            var dt = handler._padLastMs > 0 ? (now - handler._padLastMs) : 0;
            if (dt > 0 && dt < 120) {
                var inst = (rawPad * 1000.0) / Math.max(4, dt);
                handler._padVelocity = handler._padVelocity * 0.4 + inst * 0.6;
            } else {
                handler._padVelocity = rawPad * 60.0;
            }
            handler._padLastMs = now;
            handler.scrollBy(rawPad);
            return;
        }

        // Mouse wheel: exact step on single clicks, gentle acceleration on rapid spins.
        var step = 0;
        if (event.angleDelta.y !== 0)
            step = -(event.angleDelta.y / 120.0) * Math.round(handler.wheelStep * Theme.uiScale);
        else if (event.pixelDelta.y !== 0)
            step = -event.pixelDelta.y;
        if (step === 0) {
            event.accepted = false;
            return;
        }
        var dir = step > 0 ? 1 : -1;
        var wdt = handler._wheelLastMs > 0 ? (now - handler._wheelLastMs) : 1000;
        if (dir === handler._wheelDir && wdt < 90)
            handler._wheelBoost = Math.min(2.5, handler._wheelBoost + 0.35);
        else
            handler._wheelBoost = 1.0;
        handler._wheelDir = dir;
        handler._wheelLastMs = now;
        handler.scrollBy(step * handler._wheelBoost);
    }
}
