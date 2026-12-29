import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import QtCore

import Mailclient
import "components"

// Settings dialog, Roundcube-style: section navigation on the left, a
// scrollable detail pane on the right, Cancel/Save at the bottom.
// Explicit sync on open/save: controls bind to LOCAL copies, Save commits
// them to the shared SettingsBridge (+ sort via Bridge) and persists — so
// Cancel truly reverts instead of leaving half-applied in-memory state.
AppDialog {
    id: root
    title: qsTr("Settings")
    preferredWidth: 800
    preferredHeight: 640
    minWidth: 560
    minHeight: 400
    padding: Theme.lg

    signal statusMessage(string text)

    // Shared bridges owned by Main (single source of truth).
    property var settingsBridge
    property var backend
    // Passed in from Main: the DB path lives on Bridge, not SettingsBridge.
    property string dbPath: ""

    // Local edit copies (committed on Save only), filled from the bridge on
    // open.
    property bool localSentCopy
    property bool localRemoteImages
    property string localSendFormat
    property bool localIncludePlain
    property bool localAutoMark
    property int localMarkDelay
    property bool localCollectContacts
    property bool localConfirmDelete
    property string localDensity
    property string localSwipeLeft
    property string localSwipeRight
    property string localReaderFont
    property int localPlainZoom: 100
    property int localHtmlZoom: 100
    property int localComposeZoom: 100
    property string localLinkClick
    property string localStartView
    property real localUiScale: 1.0
    property string localThemeMode: "system"
    property int localSyncInterval
    property bool localQuietEnabled
    property string localQuietStart
    property string localQuietEnd
    property bool localSigEnabled
    property string localSigText
    property bool localReplyBelow
    property bool localRequestMdn
    property bool localRequestDsn
    property bool localScheduledReceipt
    property string localMaxInlineImageMb: "5"
    property string localMaxAttachmentMb: "25"
    property string localSortField
    property bool localSortDesc

    function parseSizeLimit(text, fallback) {
        var trimmed = (text || "").trim();
        if (trimmed === "")
            return Number(fallback) || 0;
        var n = parseInt(trimmed, 10);
        return isNaN(n) || n < 0 ? (Number(fallback) || 0) : Math.min(n, 2147483647);
    }

    // What each preference may hold and its default, from mailcore
    // (`settings::choices`): this form only labels the values.
    property var choices: ({})

    // Accounts & sync edits every account's defaults (-1) or one account's
    // own values. Drafts map account id -> { key: value }, "" = default.
    property int syncScopeId: -1
    property var accountSaved: ({})
    property var accountDrafts: ({})
    // Bumped on every draft edit: bindings cannot see a var mutated in place.
    property int draftRevision: 0

    // Maintenance view: local storage stats (a live read, not an edit copy)
    // plus one-shot actions. The actions apply immediately — Save/Cancel
    // below only concern the preference copies above.
    property var maintStats: ({})
    // Pending destructive maintenance action, so the confirm dialog knows
    // what it is confirming ("cleanup_temp", "evict_attachments", "trim_cache").
    property string pendingMaintAction: ""
    property string pendingMaintTitle: ""
    property string pendingMaintText: ""
    property string pendingMaintConfirm: ""

    // About view: live IMAP CAPABILITY list per account (refreshed on demand
    // over the pooled session; the JSON arrives via `job_finished`).
    property var capsAccounts: []
    property int capsAccountId: -1
    property string capsEmail: ""
    property string capsHost: ""
    property var serverCaps: []
    property string capsError: ""
    property bool capsLoading: false

    // Caption + control + optional help, stacked full-width so nothing can
    // overflow on narrow panes.
    component ChoiceRow: ColumnLayout {
        property string caption: ""
        property string help: ""
        property alias model: combo.model
        property alias currentIndex: combo.currentIndex
        signal chosen(int index)
        spacing: Theme.xs
        Layout.fillWidth: true
        Layout.topMargin: Theme.sm
        Label {
            text: caption
            color: Theme.text
            font.pixelSize: Theme.fontBase
            Layout.fillWidth: true
            wrapMode: Text.Wrap
        }
        AppComboBox {
            id: combo
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            onActivated: index => chosen(index)
        }
        Label {
            visible: help !== ""
            text: help
            color: Theme.textMuted
            font.pixelSize: Theme.fontSmall
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }
    }

    // "From HH:MM to HH:MM" for a quiet-hours window. Reports a time only
    // once it reads as one; the caller stores it via `root.quietTime`.
    component QuietTimes: Flow {
        id: quietTimes
        property string start
        property string end
        property string startHint
        property string endHint
        signal startEdited(string value)
        signal endEdited(string value)
        Layout.fillWidth: true
        spacing: Theme.sm

        Label {
            height: quietStart.height
            verticalAlignment: Text.AlignVCenter
            text: qsTr("From")
            color: Theme.text
        }
        AppTextField {
            id: quietStart
            width: Math.round(80 * Theme.uiScale)
            text: quietTimes.start
            placeholderText: quietTimes.startHint
            validator: RegularExpressionValidator {
                regularExpression: /^([01]?[0-9]|2[0-3]):[0-5][0-9]$/
            }
            Accessible.name: qsTr("Quiet hours start")
            onTextEdited: {
                if (acceptableInput)
                    quietTimes.startEdited(text);
            }
        }
        Label {
            height: quietEnd.height
            verticalAlignment: Text.AlignVCenter
            text: qsTr("to")
            color: Theme.text
        }
        AppTextField {
            id: quietEnd
            width: Math.round(80 * Theme.uiScale)
            text: quietTimes.end
            placeholderText: quietTimes.endHint
            validator: RegularExpressionValidator {
                regularExpression: /^([01]?[0-9]|2[0-3]):[0-5][0-9]$/
            }
            Accessible.name: qsTr("Quiet hours end")
            onTextEdited: {
                if (acceptableInput)
                    quietTimes.endEdited(text);
            }
        }
    }

    component HintLabel: Label {
        color: Theme.textMuted
        font.pixelSize: Theme.fontSmall
        wrapMode: Text.Wrap
        Layout.fillWidth: true
    }

    component SectionCaption: Label {
        color: Theme.textMuted
        font.pixelSize: Theme.fontTiny
        font.bold: true
        font.letterSpacing: 1
        Layout.topMargin: Theme.sm
    }

    footer: RowLayout {
        spacing: Theme.sm
        Item {
            Layout.fillWidth: true
        }
        AppButton {
            text: qsTr("Cancel")
            onClicked: root.reject()
        }
        AppButton {
            Layout.rightMargin: Theme.lg + 8
            Layout.bottomMargin: Theme.md
            Layout.topMargin: Theme.sm
            text: qsTr("Save")
            intent: "primary"
            onClicked: root.accept()
        }
    }

    // A typed time in its stored form (`HH:MM`), normalized by the core.
    function quietTime(text) {
        return settingsBridge.quiet_time_value(text);
    }

    // The values `key` offers, in display order.
    function values(key) {
        var c = root.choices[key];
        return c && c.values ? c.values : [];
    }

    function defaultOf(key) {
        var c = root.choices[key];
        return c ? c["default"] : undefined;
    }

    // Numbers compare loosely: the scale arrives as a float property.
    function sameValue(a, b) {
        return typeof a === "number" && typeof b === "number" ? Math.abs(a - b) < 0.001 : a === b;
    }

    // Index of `value` among the offered values, else of the default.
    function choiceIndex(key, value) {
        var vs = root.values(key);
        for (var i = 0; i < vs.length; i++) {
            if (root.sameValue(vs[i], value))
                return i;
        }
        for (var j = 0; j < vs.length; j++) {
            if (root.sameValue(vs[j], root.defaultOf(key)))
                return j;
        }
        return 0;
    }

    function choiceValue(key, index) {
        var vs = root.values(key);
        return index >= 0 && index < vs.length ? vs[index] : root.defaultOf(key);
    }

    function choiceLabels(key) {
        return root.values(key).map(v => root.choiceLabel(key, v));
    }

    // How a value reads in the form, worded like the Flutter form.
    function choiceLabel(key, v) {
        switch (key) {
        case "ui_scale":
            return qsTr("%1%").arg(Math.round(v * 100));
        case "plain_zoom":
        case "html_zoom":
        case "compose_zoom":
            return qsTr("%1%").arg(v);
        case "theme_mode":
            return v === "light" ? qsTr("Light") : (v === "dark" ? qsTr("Dark") : qsTr("Follow system"));
        case "reader_font_size":
            return v === "small" ? qsTr("Small") : (v === "large" ? qsTr("Large") : qsTr("Normal"));
        case "message_sort_field":
            return v === "from" ? qsTr("Sender") : (v === "subject" ? qsTr("Subject") : qsTr("Date"));
        case "list_density":
            return v === "compact" ? qsTr("Compact") : qsTr("Comfortable");
        case "swipe_left_action":
        case "swipe_right_action":
            return SwipeActions.label(v);
        case "start_view":
            return v === "inbox" ? qsTr("Inbox of the last used account") : qsTr("Folder list");
        case "mark_read_delay_secs":
            return v === 0 ? qsTr("Immediately") : qsTr("After %1 seconds").arg(v);
        case "link_click_action":
            return v === "browser" ? qsTr("Open directly in browser") : qsTr("Show safety dialog first (recommended)");
        case "compose_send_format":
            if (v === "plain")
                return qsTr("Plain text (safest)");
            if (v === "multipart")
                return qsTr("Multipart plain + HTML");
            return v === "html" ? qsTr("HTML only") : qsTr("Automatic (recommended)");
        case "sync_interval_minutes":
            if (v === 0)
                return qsTr("Manually");
            return v === 60 ? qsTr("Every hour") : qsTr("Every %1 minutes").arg(v);
        }
        return String(v);
    }

    // The app-wide quiet hours, as an account's "Default (...)" choice names them.
    function quietDefaultLabel() {
        return root.localQuietEnabled ? root.localQuietStart + "–" + root.localQuietEnd : root.onOffLabel(false);
    }

    function onOffLabel(on) {
        return on ? qsTr("on") : qsTr("off");
    }

    function syncScopeIndex() {
        for (var i = 0; i < root.capsAccounts.length; i++) {
            if (root.capsAccounts[i].id === root.syncScopeId)
                return i + 1;
        }
        return 0;
    }

    // Show one account's settings (index 0 = every account's defaults),
    // loading its overrides the first time.
    function pickSyncScope(index) {
        var id = index <= 0 ? -1 : root.capsAccounts[index - 1].id;
        if (id >= 0 && root.accountSaved[id] === undefined) {
            var view = FeedJson.parse(settingsBridge.account_settings_json(id), {});
            var saved = view.overrides || {};
            root.accountSaved[id] = saved;
            root.accountDrafts[id] = Object.assign({}, saved);
            root.draftRevision++;
        }
        root.syncScopeId = id;
    }

    function accountDraft(key) {
        var d = root.draftRevision >= 0 ? root.accountDrafts[root.syncScopeId] : undefined;
        return d ? (d[key] || "") : "";
    }

    function setAccountDraft(key, value) {
        var d = root.accountDrafts[root.syncScopeId];
        if (!d)
            return;
        d[key] = value;
        root.draftRevision++;
    }

    // Write every account draft that changed; `""` or the first error.
    function saveAccountDrafts() {
        for (var id in root.accountDrafts) {
            var writes = AccountOverrides.changes(root.accountDrafts[id], root.accountSaved[id]);
            if (AccountOverrides.isEmpty(writes))
                continue;
            var err = settingsBridge.set_account_settings(parseInt(id, 10), JSON.stringify(writes));
            if (err !== "")
                return err;
        }
        return "";
    }

    function loadCapsAccounts() {
        var arr = FeedJson.parse(root.backend ? root.backend.accounts_json : "[]", []);
        root.capsAccounts = arr;
        if (arr.length === 0) {
            root.capsAccountId = -1;
            return;
        }
        var cur = root.backend ? root.backend.current_account_id : -1;
        for (var i = 0; i < arr.length; i++) {
            if (arr[i].id === root.capsAccountId)
                // keep the current selection
                return;
        }
        for (var j = 0; j < arr.length; j++) {
            if (arr[j].id === cur) {
                root.capsAccountId = cur;
                return;
            }
        }
        root.capsAccountId = arr[0].id;
    }

    function capsAccountIndex() {
        for (var i = 0; i < root.capsAccounts.length; i++) {
            if (root.capsAccounts[i].id === root.capsAccountId)
                return i;
        }
        return 0;
    }

    function capsAccountEmails() {
        var out = [];
        for (var i = 0; i < root.capsAccounts.length; i++)
            out.push(root.capsAccounts[i].email || root.capsAccounts[i].name || "");
        return out;
    }

    // Re-read the storage stats (when the Maintenance pane shows, and after
    // every maintenance action completes — the export job reports back via `job_finished`).
    function refreshMaintStats() {
        if (!root.backend || !root.backend.maintenance_json)
            return;
        root.maintStats = FeedJson.parse(root.backend.maintenance_json(), ({}));
    }

    // Run a maintenance action and re-read the stats. Trim and eviction are
    // net-thread jobs: they return "" when queued and report through
    // `job_finished` ("Maintenance"); cleanup answers right away.
    function runMaint(action) {
        if (!root.backend || !root.backend[action])
            return;
        var r = root.backend[action]();
        if (r !== "")
            root.statusMessage(r);
        root.refreshMaintStats();
    }

    // Deleting cached data is recoverable (sync / re-download brings it
    // back), but it still asks first and says exactly what will happen.
    function askMaint(action, title, text, confirm) {
        root.pendingMaintAction = action;
        root.pendingMaintTitle = title;
        root.pendingMaintText = text;
        root.pendingMaintConfirm = confirm;
        confirmMaint.open();
    }

    function exportDatabase() {
        if (!root.backend || !root.backend.export_database)
            return;
        var base = StandardPaths.writableLocation(StandardPaths.DownloadLocation);
        var s = base.toString().replace(/\\/g, "/");
        if (s.indexOf("file:") !== 0)
            s = "file://" + s;
        exportDialog.selectedFile = s.replace(/\/+$/, "") + "/mailclient-backup.sqlite";
        exportDialog.open();
    }

    function refreshCaps() {
        if (!root.backend || !root.backend.refresh_server_capabilities)
            return;
        if (root.capsAccountId < 0) {
            root.capsError = qsTr("Add an account first");
            return;
        }
        root.capsError = "";
        root.capsLoading = true;
        var r = root.backend.refresh_server_capabilities(root.capsAccountId);
        if (r !== "") {
            root.capsLoading = false;
            root.capsError = r;
        }
    }

    onOpened: {
        settingsBridge.load();
        root.choices = FeedJson.parse(settingsBridge.choices_json(), ({}));
        root.localSentCopy = settingsBridge.sent_copy_enabled;
        root.localRemoteImages = settingsBridge.load_remote_images;
        root.localSendFormat = settingsBridge.compose_send_format;
        root.localIncludePlain = settingsBridge.compose_include_plain;
        root.localAutoMark = settingsBridge.auto_mark_read;
        root.localMarkDelay = settingsBridge.mark_read_delay_secs;
        root.localCollectContacts = settingsBridge.collect_sent_contacts;
        root.localConfirmDelete = settingsBridge.confirm_delete;
        root.localDensity = settingsBridge.list_density;
        root.localSwipeLeft = settingsBridge.swipe_left_action;
        root.localSwipeRight = settingsBridge.swipe_right_action;
        root.localReaderFont = settingsBridge.reader_font_size;
        root.localPlainZoom = settingsBridge.plain_zoom;
        root.localHtmlZoom = settingsBridge.html_zoom;
        root.localComposeZoom = settingsBridge.compose_zoom;
        root.localLinkClick = settingsBridge.link_click_action;
        root.localStartView = settingsBridge.start_view;
        root.localUiScale = settingsBridge.ui_scale;
        root.localThemeMode = settingsBridge.theme_mode;
        root.localSyncInterval = settingsBridge.sync_interval_minutes;
        root.localQuietEnabled = settingsBridge.quiet_hours_enabled;
        root.localQuietStart = settingsBridge.quiet_hours_start;
        root.localQuietEnd = settingsBridge.quiet_hours_end;
        root.localSigEnabled = settingsBridge.signature_enabled;
        root.localSigText = settingsBridge.signature_text;
        root.localReplyBelow = settingsBridge.reply_below_quote;
        root.localRequestMdn = settingsBridge.request_mdn;
        root.localRequestDsn = settingsBridge.request_dsn;
        root.localScheduledReceipt = settingsBridge.scheduled_receipt;
        root.localMaxInlineImageMb = String(settingsBridge.max_inline_image_mb);
        root.localMaxAttachmentMb = String(settingsBridge.max_attachment_mb);
        root.localSortField = root.backend ? root.backend.sort_field : root.defaultOf("message_sort_field");
        root.localSortDesc = root.backend ? root.backend.sort_descending : root.defaultOf("message_sort_desc");
        root.loadCapsAccounts();
        root.syncScopeId = -1;
        root.accountSaved = {};
        root.accountDrafts = {};
        root.draftRevision++;
        root.capsEmail = "";
        root.capsHost = "";
        root.serverCaps = [];
        root.capsError = "";
        root.refreshCaps();
    }

    // The bridge exposes its signal under the Rust name, so the handler is
    // `onJob_finished` (see Main.qml) — `onJobFinished` matches nothing.
    Connections {
        target: root.backend
        function onJob_finished(kind, status) {
            if (kind === "Maintenance") {
                root.refreshMaintStats();
                root.statusMessage(status);
                return;
            }
            if (kind !== "Capabilities")
                return;
            try {
                var p = JSON.parse(status);
                if (p.account_id !== undefined && p.account_id !== root.capsAccountId)
                    // stale response for a previously selected account
                    return;
                root.capsLoading = false;
                root.capsEmail = p.email || "";
                root.capsHost = p.imap_host || "";
                root.serverCaps = p.capabilities || [];
                root.capsError = p.error || "";
            } catch (e) {
                root.capsLoading = false;
                root.capsError = status;
                root.serverCaps = [];
            }
        }
    }

    // A small (host-clamped) dialog cannot afford a labelled side navigation
    // next to the detail pane: it collapses to an icon rail instead.
    readonly property bool compactNav: root.width < Math.round(620 * Theme.uiScale)

    RowLayout {
        anchors.fill: parent
        spacing: Theme.md

        // --- section navigation --------------------------------------
        // Keyboard: Tab focuses the list, Up/Down switch sections.
        ListView {
            id: nav
            Layout.preferredWidth: root.compactNav ? Math.round(44 * Theme.uiScale) : Math.round(168 * Theme.uiScale)
            Layout.fillHeight: true
            clip: true
            spacing: 2
            activeFocusOnTab: true
            keyNavigationEnabled: true
            Accessible.role: Accessible.PageTabList
            Accessible.name: qsTr("Settings sections")
            ScrollWheel {}
            model: [
                {
                    icon: Icons.settings,
                    label: qsTr("Interface")
                },
                {
                    icon: Icons.inbox,
                    label: qsTr("Mailbox")
                },
                {
                    icon: Icons.drafts,
                    label: qsTr("Reading")
                },
                {
                    icon: Icons.edit,
                    label: qsTr("Composing")
                },
                {
                    icon: Icons.sync,
                    label: qsTr("Accounts & sync")
                },
                {
                    icon: Icons.build,
                    label: qsTr("Maintenance")
                },
                {
                    icon: Icons.info,
                    label: qsTr("About")
                }
            ]
            delegate: Item {
                id: navItem
                required property var modelData
                readonly property string label: modelData.label
                required property int index
                width: nav.width
                height: Math.round(38 * Theme.uiScale)
                Accessible.role: Accessible.PageTab
                Accessible.name: navItem.label
                Accessible.selected: nav.currentIndex === navItem.index
                Rectangle {
                    anchors.fill: parent
                    radius: Theme.radius
                    color: nav.currentIndex === navItem.index ? Theme.selected : "transparent"
                    border.width: nav.activeFocus && nav.currentIndex === navItem.index ? 2 : 0
                    border.color: Theme.accent
                }
                Rectangle {
                    width: 3
                    height: parent.height - 10
                    anchors.left: parent.left
                    anchors.leftMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    radius: 2
                    color: Theme.accent
                    visible: nav.currentIndex === navItem.index
                }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: root.compactNav ? Theme.xs : Theme.md
                    anchors.rightMargin: root.compactNav ? Theme.xs : Theme.sm
                    spacing: Math.round(6 * Theme.uiScale)
                    Label {
                        Layout.fillWidth: root.compactNav
                        Layout.preferredWidth: Theme.pillHeight
                        horizontalAlignment: Text.AlignHCenter
                        text: navItem.modelData.icon
                        font.family: Icons.fontFamily
                        font.pixelSize: Theme.pillHeight
                        color: nav.currentIndex === navItem.index ? Theme.accent : Theme.textMuted
                    }
                    Label {
                        visible: !root.compactNav
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: navItem.label
                        color: nav.currentIndex === navItem.index ? Theme.text : Theme.textMuted
                        font.pixelSize: Theme.fontBase
                        font.bold: nav.currentIndex === navItem.index
                        elide: Text.ElideRight
                    }
                }
                MouseArea {
                    id: navMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: nav.currentIndex = navItem.index
                }
                // The icon rail has no labels: name the section on hover.
                ToolTip.visible: root.compactNav && navMouse.containsMouse
                ToolTip.text: navItem.label
                ToolTip.delay: 400
            }
        }

        Rectangle {
            Layout.preferredWidth: 1
            Layout.fillHeight: true
            color: Theme.border
        }

        // --- scrollable detail panes ----------------------------------
        StackLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            currentIndex: nav.currentIndex

            // Interface.
            ScrollView {
                id: interfaceScroll
                ScrollWheel {
                    flickable: interfaceScroll.contentItem as Flickable
                }
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ColumnLayout {
                    width: interfaceScroll.availableWidth
                    spacing: Theme.sm

                    SectionCaption {
                        text: qsTr("INTERFACE")
                    }

                    ChoiceRow {
                        caption: qsTr("Theme")
                        model: root.choiceLabels("theme_mode")
                        currentIndex: root.choiceIndex("theme_mode", root.localThemeMode)
                        onChosen: index => {
                            root.localThemeMode = root.choiceValue("theme_mode", index);
                        }
                    }
                    ChoiceRow {
                        caption: qsTr("Interface scale")
                        model: root.choiceLabels("ui_scale")
                        currentIndex: root.choiceIndex("ui_scale", root.localUiScale)
                        help: qsTr(
                                  "Scales type and controls across the whole app. The desktop zoom still applies on top of this.")
                        onChosen: index => {
                            root.localUiScale = root.choiceValue("ui_scale", index);
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        text: qsTr("Preview: Inbox · New message")
                        color: Theme.text
                        font.pixelSize: Theme.baseFontAt(root.localUiScale)
                    }
                    ChoiceRow {
                        caption: qsTr("Mail text size")
                        model: root.choiceLabels("reader_font_size")
                        currentIndex: root.choiceIndex("reader_font_size", root.localReaderFont)
                        help: qsTr("Scales plain text and HTML messages, including text with a fixed font size.")
                        onChosen: index => {
                            root.localReaderFont = root.choiceValue("reader_font_size", index);
                        }
                    }
                    ChoiceRow {
                        caption: qsTr("Start in")
                        model: root.choiceLabels("start_view")
                        currentIndex: root.choiceIndex("start_view", root.localStartView)
                        help: qsTr(
                                  "Where the app opens when started in a narrow window. Wider windows show folders and messages side by side.")
                        onChosen: index => {
                            root.localStartView = root.choiceValue("start_view", index);
                        }
                    }
                }
            }

            // Mailbox view.
            ScrollView {
                id: mailboxScroll
                ScrollWheel {
                    flickable: mailboxScroll.contentItem as Flickable
                }
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ColumnLayout {
                    width: mailboxScroll.availableWidth
                    spacing: Theme.sm

                    SectionCaption {
                        text: qsTr("MAILBOX VIEW")
                    }

                    ChoiceRow {
                        caption: qsTr("Sort messages by")
                        model: root.choiceLabels("message_sort_field")
                        currentIndex: root.choiceIndex("message_sort_field", root.localSortField)
                        onChosen: index => {
                            root.localSortField = root.choiceValue("message_sort_field", index);
                        }
                    }
                    ChoiceRow {
                        caption: qsTr("Order")
                        model: [qsTr("Newest first"), qsTr("Oldest first")]
                        currentIndex: root.localSortDesc ? 0 : 1
                        onChosen: index => {
                            root.localSortDesc = index === 0;
                        }
                    }
                    ChoiceRow {
                        caption: qsTr("Density")
                        model: root.choiceLabels("list_density")
                        currentIndex: root.choiceIndex("list_density", root.localDensity)
                        help: qsTr("Compact hides the preview line and tightens the rows.")
                        onChosen: index => {
                            root.localDensity = root.choiceValue("list_density", index);
                        }
                    }
                    ChoiceRow {
                        caption: qsTr("Swipe left")
                        model: root.choiceLabels("swipe_left_action")
                        currentIndex: root.choiceIndex("swipe_left_action", root.localSwipeLeft)
                        help: qsTr("What dragging a message row to the left does. None leaves that direction unused.")
                        onChosen: index => {
                            root.localSwipeLeft = root.choiceValue("swipe_left_action", index);
                        }
                    }
                    ChoiceRow {
                        caption: qsTr("Swipe right")
                        model: root.choiceLabels("swipe_right_action")
                        currentIndex: root.choiceIndex("swipe_right_action", root.localSwipeRight)
                        help: qsTr("What dragging a message row to the right does. None leaves that direction unused.")
                        onChosen: index => {
                            root.localSwipeRight = root.choiceValue("swipe_right_action", index);
                        }
                    }
                    AppCheckBox {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.sm
                        checked: root.localConfirmDelete
                        text: qsTr("Confirm before moving mail to Trash")
                        onToggled: root.localConfirmDelete = checked
                    }
                    HintLabel {
                        text: qsTr(
                                  "Single deletes, bulk deletes and the Delete key ask first. Permanent deletes always ask.")
                    }
                }
            }

            // Reading mail.
            ScrollView {
                id: readingScroll
                ScrollWheel {
                    flickable: readingScroll.contentItem as Flickable
                }
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ColumnLayout {
                    width: readingScroll.availableWidth
                    spacing: Theme.sm

                    SectionCaption {
                        text: qsTr("READING MAIL")
                    }

                    ChoiceRow {
                        caption: qsTr("Plain text zoom")
                        model: root.choiceLabels("plain_zoom")
                        currentIndex: root.choiceIndex("plain_zoom", root.localPlainZoom)
                        onChosen: index => root.localPlainZoom = root.choiceValue("plain_zoom", index)
                    }
                    ChoiceRow {
                        caption: qsTr("HTML zoom")
                        model: root.choiceLabels("html_zoom")
                        currentIndex: root.choiceIndex("html_zoom", root.localHtmlZoom)
                        help: qsTr("These adjust the message body only. 100% keeps the sizes set under Interface.")
                        onChosen: index => root.localHtmlZoom = root.choiceValue("html_zoom", index)
                    }

                    AppCheckBox {
                        Layout.fillWidth: true
                        checked: root.localAutoMark
                        text: qsTr("Automatically mark messages as read when viewed")
                        onToggled: root.localAutoMark = checked
                    }
                    ChoiceRow {
                        caption: qsTr("Mark as read")
                        enabled: root.localAutoMark
                        model: root.choiceLabels("mark_read_delay_secs")
                        currentIndex: root.choiceIndex("mark_read_delay_secs", root.localMarkDelay)
                        help: qsTr(
                                  "With a delay, only messages still open when the timer elapses count as read. Right-click any message to mark it read or unread manually.")
                        onChosen: index => {
                            root.localMarkDelay = root.choiceValue("mark_read_delay_secs", index);
                        }
                    }
                    AppCheckBox {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.sm
                        checked: root.localRemoteImages
                        text: qsTr("Load remote images in HTML mail (not recommended)")
                        onToggled: root.localRemoteImages = checked
                    }
                    HintLabel {
                        text: qsTr(
                                  "Remote images can track opens. Blocked images still offer a one-click “Show once” banner per message.")
                    }
                    ChoiceRow {
                        caption: qsTr("Clicking a link in a message")
                        model: root.choiceLabels("link_click_action")
                        currentIndex: root.choiceIndex("link_click_action", root.localLinkClick)
                        help: qsTr(
                                  "The safety dialog shows the link's real address before anything opens, so disguised links cannot surprise you.")
                        onChosen: index => {
                            root.localLinkClick = root.choiceValue("link_click_action", index);
                        }
                    }
                }
            }

            // Composing mail.
            ScrollView {
                id: composingScroll
                ScrollWheel {
                    flickable: composingScroll.contentItem as Flickable
                }
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ColumnLayout {
                    width: composingScroll.availableWidth
                    spacing: Theme.sm

                    SectionCaption {
                        text: qsTr("COMPOSING MAIL")
                    }
                    ChoiceRow {
                        caption: qsTr("Editor zoom")
                        model: root.choiceLabels("compose_zoom")
                        currentIndex: root.choiceIndex("compose_zoom", root.localComposeZoom)
                        help: qsTr("Changes the editor view only. Recipients see the original formatting.")
                        onChosen: index => root.localComposeZoom = root.choiceValue("compose_zoom", index)
                    }

                    ChoiceRow {
                        caption: qsTr("Send mail as")
                        model: root.choiceLabels("compose_send_format")
                        currentIndex: root.choiceIndex("compose_send_format", root.localSendFormat)
                        onChosen: index => {
                            root.localSendFormat = root.choiceValue("compose_send_format", index);
                        }
                    }
                    AppCheckBox {
                        Layout.fillWidth: true
                        checked: root.localIncludePlain
                        text: qsTr("Always include a plain-text version alongside HTML")
                        onToggled: root.localIncludePlain = checked
                    }
                    HintLabel {
                        text: qsTr(
                                  "Automatic sends plain text unless the message uses formatting (bold, links, lists, quotes); attachments always travel as multipart. The plain-text twin keeps every client readable.")
                    }
                    ChoiceRow {
                        caption: qsTr("Replies start")
                        model: [qsTr("Above the quote"), qsTr("Below the quote")]
                        currentIndex: root.localReplyBelow ? 1 : 0
                        onChosen: index => {
                            root.localReplyBelow = index === 1;
                        }
                    }
                    AppCheckBox {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.sm
                        checked: root.localSigEnabled
                        text: qsTr("Use a signature")
                        onToggled: root.localSigEnabled = checked
                    }
                    TextArea {
                        id: sigArea
                        Layout.fillWidth: true
                        Layout.preferredHeight: 96
                        enabled: root.localSigEnabled
                        text: root.localSigText
                        wrapMode: TextArea.Wrap
                        selectByMouse: true
                        color: Theme.text
                        placeholderText: qsTr("Kind regards, …")
                        placeholderTextColor: Theme.textMuted
                        font.pixelSize: Theme.fontBase
                        onTextChanged: root.localSigText = text
                        background: Rectangle {
                            radius: Theme.radius
                            color: Theme.bg
                            border.width: 1
                            border.color: sigArea.activeFocus ? Theme.accent : Theme.border
                        }
                    }
                    HintLabel {
                        text: qsTr("Added to new mail, replies and forwards, separated by “-- ”.")
                    }
                    AppCheckBox {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.sm
                        checked: root.localRequestMdn
                        text: qsTr("Offer a read receipt")
                        onToggled: root.localRequestMdn = checked
                    }
                    HintLabel {
                        text: qsTr(
                                  "Shows a read receipt toggle in the composer. Recipients may ignore the request; it only asks.")
                    }
                    AppCheckBox {
                        Layout.fillWidth: true
                        checked: root.localRequestDsn
                        text: qsTr("Offer a delivery confirmation")
                        onToggled: root.localRequestDsn = checked
                    }
                    HintLabel {
                        text: qsTr(
                                  "Shows a delivery confirmation toggle in the composer. The receiving server reports once the mail is in the mailbox, where every server on the way supports it.")
                    }
                    HintLabel {
                        text: qsTr("Both toggles start off on every mail.")
                    }
                    AppCheckBox {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.sm
                        checked: root.localScheduledReceipt
                        text: qsTr("Mail me a receipt for scheduled sends")
                        onToggled: root.localScheduledReceipt = checked
                    }
                    HintLabel {
                        text: qsTr(
                                  "Pre-checks the same toggle in the Send-later dialog, where it can still be changed for one mail. When the send goes out, this device mails itself a note naming the subject, the time and how many recipients it had.")
                    }
                    Label {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.sm
                        text: qsTr("Max inline image size")
                        color: Theme.text
                        font.pixelSize: Theme.fontBase
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.sm
                        AppTextField {
                            Layout.preferredWidth: Math.round(110 * Theme.uiScale)
                            Layout.minimumWidth: 0
                            text: root.localMaxInlineImageMb
                            placeholderText: String(root.defaultOf("max_inline_image_mb") || 5)
                            validator: RegularExpressionValidator {
                                regularExpression: /^[0-9]*$/
                            }
                            Accessible.name: qsTr("Max inline image size in MB")
                            onTextEdited: root.localMaxInlineImageMb = text
                        }
                        Label {
                            text: qsTr("MB")
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontBase
                        }
                        Item {
                            Layout.fillWidth: true
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.sm
                        text: qsTr("Max attachment size")
                        color: Theme.text
                        font.pixelSize: Theme.fontBase
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.sm
                        AppTextField {
                            Layout.preferredWidth: Math.round(110 * Theme.uiScale)
                            Layout.minimumWidth: 0
                            text: root.localMaxAttachmentMb
                            placeholderText: String(root.defaultOf("max_attachment_mb") || 25)
                            validator: RegularExpressionValidator {
                                regularExpression: /^[0-9]*$/
                            }
                            Accessible.name: qsTr("Max attachment size in MB")
                            onTextEdited: root.localMaxAttachmentMb = text
                        }
                        Label {
                            text: qsTr("MB")
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontBase
                        }
                        Item {
                            Layout.fillWidth: true
                        }
                    }
                    HintLabel {
                        text: qsTr(
                                  "0 disables the client limit. Mail servers still enforce their own message size limit.")
                    }
                }
            }

            // Accounts & sync.
            ScrollView {
                id: accountsScroll
                ScrollWheel {
                    flickable: accountsScroll.contentItem as Flickable
                }
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ColumnLayout {
                    width: accountsScroll.availableWidth
                    spacing: Theme.sm

                    SectionCaption {
                        text: qsTr("ACCOUNTS & SYNC")
                    }

                    ChoiceRow {
                        visible: root.capsAccounts.length > 0
                        caption: qsTr("Settings for")
                        model: [qsTr("All accounts")].concat(root.capsAccountEmails())
                        currentIndex: root.syncScopeIndex()
                        help: root.syncScopeId < 0 ? qsTr("Accounts use these unless they set their own.") : ""
                        onChosen: index => root.pickSyncScope(index)
                    }

                    // Every account's defaults.
                    ColumnLayout {
                        visible: root.syncScopeId < 0
                        Layout.fillWidth: true
                        spacing: Theme.sm

                        AppCheckBox {
                            Layout.fillWidth: true
                            checked: root.localSentCopy
                            text: qsTr("Save a copy of sent mail in Sent")
                            onToggled: root.localSentCopy = checked
                        }
                        AppCheckBox {
                            Layout.fillWidth: true
                            checked: root.localCollectContacts
                            text: qsTr("Suggest recipients from sent mail")
                            onToggled: root.localCollectContacts = checked
                        }
                        HintLabel {
                            text: qsTr("Addresses you sent to are suggested while composing.")
                        }
                        ChoiceRow {
                            caption: qsTr("Check for new mail")
                            model: root.choiceLabels("sync_interval_minutes")
                            currentIndex: root.choiceIndex("sync_interval_minutes", root.localSyncInterval)
                            help: qsTr("Automatic checks only run while the app is idle, never mid-action.")
                            onChosen: index => {
                                root.localSyncInterval = root.choiceValue("sync_interval_minutes", index);
                            }
                        }
                        AppCheckBox {
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.sm
                            checked: root.localQuietEnabled
                            text: qsTr("Quiet hours")
                            onToggled: root.localQuietEnabled = checked
                        }
                        HintLabel {
                            text: qsTr(
                                      "Between these times the automatic check skips accounts while the window is not active. Syncing by hand still checks. Each account can choose its own.")
                        }
                        QuietTimes {
                            visible: root.localQuietEnabled
                            start: root.localQuietStart
                            end: root.localQuietEnd
                            startHint: root.defaultOf("quiet_hours_start") || ""
                            endHint: root.defaultOf("quiet_hours_end") || ""
                            onStartEdited: value => root.localQuietStart = root.quietTime(value)
                            onEndEdited: value => root.localQuietEnd = root.quietTime(value)
                        }
                    }

                    // One account's own values. Rebuilt per account (the
                    // model is its id), so no combo keeps another's index.
                    Repeater {
                        model: root.syncScopeId >= 0 ? [root.syncScopeId] : []
                        delegate: ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Theme.sm

                            AppCheckBox {
                                Layout.fillWidth: true
                                checked: root.accountDraft("combined_inbox") === "1"
                                text: qsTr("Include this account in Combined Inbox")
                                onToggled: root.setAccountDraft("combined_inbox", checked ? "1" : "0")
                            }
                            HintLabel {
                                text: qsTr("Only this account's inbox is included; its other folders stay separate.")
                            }

                            ChoiceRow {
                                caption: qsTr("Check for new mail")
                                model: [qsTr("Default (%1)").arg(root.choiceLabel("sync_interval_minutes",
                                                                                  root.localSyncInterval))].concat(
                                    root.choiceLabels("sync_interval_minutes"))
                                currentIndex: AccountOverrides.intervalIndex(root.accountDraft("sync_interval_minutes"),
                                                                             root.values("sync_interval_minutes"))
                                help: qsTr("Automatic checks only run while the app is idle, never mid-action.")
                                onChosen: index => root.setAccountDraft("sync_interval_minutes",
                                                                        AccountOverrides.intervalValue(index,
                                                                                                       root.values(
                                                                                                           "sync_interval_minutes")))
                            }
                            ChoiceRow {
                                caption: qsTr("Save a copy of sent mail in Sent")
                                model: [qsTr("Default (%1)").arg(root.onOffLabel(root.localSentCopy)), qsTr("On"), qsTr(
                                        "Off")]
                                currentIndex: AccountOverrides.flagIndex(root.accountDraft("sent_copy_enabled"))
                                onChosen: index => root.setAccountDraft("sent_copy_enabled", AccountOverrides.flagValue(
                                                                            index))
                            }
                            ChoiceRow {
                                caption: qsTr("Suggest recipients from sent mail")
                                model: [qsTr("Default (%1)").arg(root.onOffLabel(root.localCollectContacts)), qsTr("On"),
                                    qsTr("Off")]
                                currentIndex: AccountOverrides.flagIndex(root.accountDraft("collect_sent_contacts"))
                                onChosen: index => root.setAccountDraft("collect_sent_contacts",
                                                                        AccountOverrides.flagValue(index))
                            }
                            ChoiceRow {
                                caption: qsTr("Quiet hours")
                                model: [qsTr("Default (%1)").arg(root.quietDefaultLabel()), qsTr("On"), qsTr("Off")]
                                currentIndex: AccountOverrides.flagIndex(root.accountDraft("quiet_hours_enabled"))
                                help: qsTr(
                                          "Between these times the automatic check skips this account while the window is not active. Syncing by hand still checks.")
                                onChosen: index => {
                                    root.setAccountDraft("quiet_hours_enabled", AccountOverrides.flagValue(index));
                                    // Own times only go with an own window.
                                    if (index !== 1) {
                                        root.setAccountDraft("quiet_hours_start", "");
                                        root.setAccountDraft("quiet_hours_end", "");
                                    }
                                }
                            }
                            QuietTimes {
                                visible: root.accountDraft("quiet_hours_enabled") === "1"
                                // Overrides are stored normalized (`HH:MM`) by the core.
                                start: root.accountDraft("quiet_hours_start") || root.localQuietStart
                                end: root.accountDraft("quiet_hours_end") || root.localQuietEnd
                                startHint: root.localQuietStart
                                endHint: root.localQuietEnd
                                onStartEdited: value => root.setAccountDraft("quiet_hours_start", root.quietTime(value))
                                onEndEdited: value => root.setAccountDraft("quiet_hours_end", root.quietTime(value))
                            }
                        }
                    }
                }
            }

            // Maintenance: storage stats plus one-shot local actions. The
            // actions apply immediately (they are not part of Save); every
            // one is local-only and never touches the mail server.
            ScrollView {
                id: maintenanceScroll
                ScrollWheel {
                    flickable: maintenanceScroll.contentItem as Flickable
                }
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                // The stats stat files and count rows on the GUI thread:
                // only when this pane is actually shown, not on every open.
                onVisibleChanged: {
                    if (visible)
                        root.refreshMaintStats();
                }
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ColumnLayout {
                    width: maintenanceScroll.availableWidth
                    spacing: Theme.sm

                    SectionCaption {
                        text: qsTr("STORAGE")
                    }

                    Label {
                        Layout.fillWidth: true
                        text: qsTr("Database: %1").arg(root.maintStats.db_display || "")
                        color: Theme.text
                        font.pixelSize: Theme.fontBase
                    }
                    Label {
                        Layout.fillWidth: true
                        text: qsTr("%n message(s) cached", "", root.maintStats.message_count || 0)
                        color: Theme.text
                        font.pixelSize: Theme.fontBase
                    }
                    Label {
                        Layout.fillWidth: true
                        text: qsTr("Downloaded files: %1").arg(root.maintStats.cached_display || "")
                        color: Theme.text
                        font.pixelSize: Theme.fontBase
                    }
                    Label {
                        Layout.fillWidth: true
                        text: qsTr("Temporary files: %1").arg(root.maintStats.temp_display || "")
                        color: Theme.text
                        font.pixelSize: Theme.fontBase
                    }
                    HintLabel {
                        text: root.maintStats.db_path || ""
                    }
                    AppButton {
                        text: qsTr("Refresh")
                        onClicked: root.refreshMaintStats()
                    }

                    SectionCaption {
                        text: qsTr("DATABASE BACKUP")
                    }

                    HintLabel {
                        text: qsTr("Saves a consistent copy of the local mail database. Your mail stays where it is.")
                    }
                    AppButton {
                        text: qsTr("Export database…")
                        onClicked: root.exportDatabase()
                    }

                    SectionCaption {
                        text: qsTr("CACHE")
                    }

                    HintLabel {
                        text: qsTr(
                                  "Frees local space only — nothing here touches the mail server. Trimmed messages return with the next sync; removed files download again when opened.")
                    }
                    Flow {
                        Layout.fillWidth: true
                        spacing: Theme.sm
                        AppButton {
                            text: qsTr("Clean temporary files")
                            onClicked: root.askMaint("cleanup_temp", qsTr("Clean temporary files?"), qsTr(
                                                         "Delete staged viewer copies? They are re-created the next time an attachment is opened. Mail on the server is untouched."),
                                                     qsTr("Clean"))
                        }
                        AppButton {
                            text: qsTr("Remove downloaded files")
                            onClicked: root.askMaint("evict_attachments", qsTr("Remove downloaded files?"), qsTr(
                                                         "Delete downloaded attachment files from this device? Names and sizes stay, and files download again when opened. Mail on the server is untouched."),
                                                     qsTr("Remove"))
                        }
                        AppButton {
                            text: qsTr("Trim old messages")
                            onClicked: {
                                var keep = root.maintStats.keep_per_folder || 200;
                                root.askMaint("trim_cache", qsTr("Trim old messages?"), qsTr(
                                                  "Delete cached messages past the newest %n per folder from this device? Drafts and unsent mail are kept, and trimmed mail returns with the next sync. Mail on the server is untouched.",
                                                  "", keep), qsTr("Trim"));
                            }
                        }
                    }
                }
            }

            // About: version + licence + per-account server capabilities.
            ScrollView {
                id: aboutScroll
                ScrollWheel {
                    flickable: aboutScroll.contentItem as Flickable
                }
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ColumnLayout {
                    width: aboutScroll.availableWidth
                    spacing: Theme.sm

                    SectionCaption {
                        text: qsTr("ABOUT")
                    }

                    Label {
                        Layout.fillWidth: true
                        text: qsTr("Mailclient %1").arg(root.backend ? root.backend.app_version : "")
                        color: Theme.text
                        font.pixelSize: Theme.fontMedium
                        font.bold: true
                    }
                    Label {
                        Layout.fillWidth: true
                        text: qsTr("License: %1").arg(root.backend ? root.backend.app_license : "")
                        color: Theme.text
                        font.pixelSize: Theme.fontBase
                    }
                    HintLabel {
                        text: qsTr(
                                  "Free software under the MIT and Apache-2.0 licenses; see the source for the full texts.")
                    }
                    Label {
                        Layout.fillWidth: true
                        text: qsTr("Database: %1").arg(root.dbPath)
                        color: Theme.textMuted
                        elide: Text.ElideLeft
                        font.pixelSize: Theme.fontSmall
                    }

                    SectionCaption {
                        text: qsTr("SERVER CAPABILITIES")
                    }

                    HintLabel {
                        text: qsTr("Live IMAP features reported by each account's server. Refresh contacts the server.")
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.sm
                        AppComboBox {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            enabled: root.capsAccounts.length > 0
                            model: root.capsAccountEmails()
                            currentIndex: root.capsAccountIndex()
                            onActivated: index => {
                                if (index >= 0 && index < root.capsAccounts.length) {
                                    root.capsAccountId = root.capsAccounts[index].id;
                                    root.refreshCaps();
                                }
                            }
                        }
                        AppButton {
                            text: qsTr("Refresh")
                            enabled: !root.capsLoading && root.capsAccountId >= 0
                            onClicked: root.refreshCaps()
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: root.capsEmail !== "" || root.capsHost !== ""
                        text: root.capsEmail !== "" ? qsTr("%1 · %2").arg(root.capsEmail).arg(root.capsHost) :
                                                      root.capsHost
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                        elide: Text.ElideRight
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: root.capsLoading
                        text: qsTr("Contacting server…")
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: root.capsError !== "" && !root.capsLoading
                        text: root.capsError
                        color: Theme.danger
                        font.pixelSize: Theme.fontSmall
                        wrapMode: Text.Wrap
                    }
                    Flow {
                        Layout.fillWidth: true
                        visible: !root.capsLoading && root.capsError === "" && root.serverCaps.length > 0
                        spacing: Theme.xs
                        Repeater {
                            model: root.serverCaps
                            delegate: Rectangle {
                                required property var modelData
                                radius: Theme.radius
                                color: Theme.bgAlt
                                border.width: 1
                                border.color: Theme.border
                                width: capLabel.implicitWidth + 2 * Theme.sm
                                height: capLabel.implicitHeight + 2 * Theme.xs
                                Label {
                                    id: capLabel
                                    anchors.centerIn: parent
                                    text: parent.modelData
                                    color: Theme.text
                                    font.pixelSize: Theme.fontSmall
                                    font.family: "monospace"
                                }
                            }
                        }
                    }
                    HintLabel {
                        visible: !root.capsLoading && root.capsError === "" && root.serverCaps.length === 0
                        text: root.capsAccounts.length === 0 ? qsTr("Add an account first.") : qsTr(
                                                                   "No capabilities loaded yet — press Refresh.")
                    }
                }
            }
        }
    }

    // Confirm for the destructive maintenance actions (see Accounts.qml:
    // explicit footer instead of standardButtons, so it matches the theme).
    Dialog {
        id: confirmMaint
        title: root.pendingMaintTitle
        modal: true
        anchors.centerIn: parent
        width: Math.min(440, root.width - 2 * Theme.lg)
        padding: Theme.lg

        background: Rectangle {
            color: Theme.bg
            radius: Theme.radiusLg
            border.width: 1
            border.color: Theme.border
        }

        footer: RowLayout {
            spacing: Theme.sm
            Item {
                Layout.fillWidth: true
            }
            AppButton {
                text: qsTr("Cancel")
                onClicked: confirmMaint.close()
            }
            AppButton {
                Layout.rightMargin: Theme.lg
                Layout.bottomMargin: Theme.md
                Layout.topMargin: Theme.sm
                text: root.pendingMaintConfirm
                intent: "danger"
                onClicked: {
                    root.runMaint(root.pendingMaintAction);
                    root.pendingMaintAction = "";
                    confirmMaint.close();
                }
            }
        }

        Label {
            width: parent.width
            wrapMode: Text.Wrap
            color: Theme.text
            font.pixelSize: Theme.fontBase
            text: root.pendingMaintText
        }
    }

    FileDialog {
        id: exportDialog
        title: qsTr("Export database")
        fileMode: FileDialog.SaveFile
        nameFilters: ["SQLite (*.sqlite)", "All files (*)"]
        onAccepted: {
            if (root.backend && root.backend.export_database) {
                root.statusMessage(qsTr("Exporting…"));
                var r = root.backend.export_database(selectedFile.toString());
                // Queued jobs report back via job_finished; a refusal (e.g.
                // busy) answers here.
                if (r !== "")
                    root.statusMessage(r);
            }
        }
    }

    onAccepted: {
        settingsBridge.sent_copy_enabled = root.localSentCopy;
        settingsBridge.load_remote_images = root.localRemoteImages;
        settingsBridge.compose_send_format = root.localSendFormat;
        settingsBridge.compose_include_plain = root.localIncludePlain;
        settingsBridge.auto_mark_read = root.localAutoMark;
        settingsBridge.mark_read_delay_secs = root.localMarkDelay;
        settingsBridge.collect_sent_contacts = root.localCollectContacts;
        settingsBridge.confirm_delete = root.localConfirmDelete;
        settingsBridge.list_density = root.localDensity;
        settingsBridge.swipe_left_action = root.localSwipeLeft;
        settingsBridge.swipe_right_action = root.localSwipeRight;
        settingsBridge.reader_font_size = root.localReaderFont;
        settingsBridge.plain_zoom = root.localPlainZoom;
        settingsBridge.html_zoom = root.localHtmlZoom;
        settingsBridge.compose_zoom = root.localComposeZoom;
        settingsBridge.link_click_action = root.localLinkClick;
        settingsBridge.start_view = root.localStartView;
        settingsBridge.ui_scale = root.localUiScale;
        settingsBridge.theme_mode = root.localThemeMode;
        settingsBridge.sync_interval_minutes = root.localSyncInterval;
        settingsBridge.quiet_hours_enabled = root.localQuietEnabled;
        settingsBridge.quiet_hours_start = root.localQuietStart;
        settingsBridge.quiet_hours_end = root.localQuietEnd;
        settingsBridge.signature_enabled = root.localSigEnabled;
        settingsBridge.signature_text = root.localSigText;
        settingsBridge.reply_below_quote = root.localReplyBelow;
        settingsBridge.request_mdn = root.localRequestMdn;
        settingsBridge.request_dsn = root.localRequestDsn;
        settingsBridge.scheduled_receipt = root.localScheduledReceipt;
        settingsBridge.max_inline_image_mb = root.parseSizeLimit(root.localMaxInlineImageMb, root.defaultOf(
                                                                     "max_inline_image_mb"));
        settingsBridge.max_attachment_mb = root.parseSizeLimit(root.localMaxAttachmentMb, root.defaultOf(
                                                                   "max_attachment_mb"));
        var saveError = settingsBridge.save();
        var accountError = root.saveAccountDrafts();
        // Sort lives on Bridge (shared with the list header menu).
        if (root.backend && root.backend.set_sort && (root.localSortField !== root.backend.sort_field
                                                      || root.localSortDesc !== root.backend.sort_descending))
            root.backend.set_sort(root.localSortField, root.localSortDesc);
        root.statusMessage(saveError !== "" ? saveError : (accountError !== "" ? accountError : qsTr(
                                                                                     "Settings saved")));
    }
}
