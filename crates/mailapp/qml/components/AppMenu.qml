import QtQuick
import QtQuick.Controls

import Mailclient

// Themed popup menu. Static children are `AppMenuItem`s, which style
// themselves. The `delegate` below styles generated rows — in particular
// submenu trigger items when an `AppMenu` is nested inside another `AppMenu`
// (pass an `Icons.*` glyph via `icon.name` on the nested menu).
Menu {
    id: control

    implicitWidth: Math.round(280 * Theme.uiScale)
    padding: Theme.xs

    delegate: MenuItem {
        id: menuItem
        implicitHeight: Theme.controlHeight

        arrow: Text {
            x: menuItem.width - width - Theme.sm
            y: (menuItem.height - height) / 2
            visible: menuItem.subMenu !== null
            text: Icons.chevronRight
            font.family: Icons.fontFamily
            font.pixelSize: Theme.fontMedium
            color: Theme.textMuted
        }

        contentItem: Row {
            spacing: Theme.sm

            Text {
                visible: menuItem.icon.name !== ""
                width: visible ? Theme.pillHeight : 0
                anchors.verticalCenter: parent.verticalCenter
                text: menuItem.icon.name
                font.family: Icons.fontFamily
                font.pixelSize: Theme.fontMedium
                horizontalAlignment: Text.AlignHCenter
                color: Theme.textMuted
                opacity: menuItem.enabled ? 1.0 : 0.5
                elide: Text.ElideRight
            }
            Text {
                text: menuItem.text
                anchors.verticalCenter: parent.verticalCenter
                width: menuItem.availableWidth - (menuItem.icon.name !== "" ? Theme.pillHeight + parent.spacing : 0) - (menuItem.subMenu
                                                                                                                        !== null
                                                                                                                        ? Theme.pillHeight :
                                                                                                                          0)
                color: menuItem.enabled ? Theme.text : Theme.textMuted
                font.pixelSize: Theme.fontBase
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }

        background: Rectangle {
            radius: Theme.radius
            color: menuItem.highlighted ? Theme.hover : "transparent"
        }
    }

    background: Rectangle {
        radius: Theme.radius
        color: Theme.bgRaised
        border.width: 1
        border.color: Theme.border
    }
}
