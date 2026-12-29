import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import QtCore

import Mailclient
import "components"

// Message list. Expects `messages` to be an array of plain objects with
// {uid, subject, from, from_name, date, snippet, unread, starred}
// (Main.qml's feed).
//
// Selection is keyed on UID, never on the row index (flaw F1). The old code
// bound `ListView.currentIndex` to a property, then reassigned it from a
// click and re-emitted selection from `onCurrentIndexChanged`; every feed
// reload cleared the model, which reset currentIndex, which fired selection
// again and dragged the highlight back to row 0. Now clicks report a UID
// upwards, the highlight is derived from `currentUid`, and a model rebuild
// cannot move the selection.
//
// Multi-select (Roundcube-style) lives alongside the preview selection:
// checkboxes fill `selectedKeys` (row keys: the UID in a folder, folder id
// plus UID for search hits; pruned when the feed drops rows), the header
// box selects the visible page, and the bulk bar acts on the whole checkbox
// set — one backend call per folder it spans.
Rectangle {
    id: root

    // Plain JS array, not a ListModel: see qml/ModelSync.qml for why the feed
    // is never handed around as model-owned objects.
    property var messages: []
    property bool combined: false
    // Cached rows across the combined inboxes; more than `messages` holds
    // means "Show more" has another page to load.
    property int combinedTotal: 0
    // Keyboard cursor (row key) of the combined list, which has no open
    // message: Up/Down move it, Return opens its row (Main).
    property string combinedCursorKey: ""
    readonly property bool combinedHasMore: root.combined && root.filterText === "" && (root.messages || []).length
                                            < root.combinedTotal
    property int currentUid: -1
    property string folderName: ""
    property string filterText: ""
    // The app bridge, for the core's list filter (`search::filter_matches`).
    property var backend
    // The account the list belongs to (Main binds the selected one); search
    // hits name their folder by path within it.
    property int accountId: -1
    // Quick filters for the current list: each checked entry narrows the
    // visible rows (AND-combined). They apply in folder and search modes.
    property bool filterUnread: false
    property bool filterStarred: false
    property bool filterAttachments: false
    // Date quick-filter: `YYYY-MM-DD` bounds, "" = unset. `filterAfter` is
    // inclusive (mail on/after that day), `filterBefore` exclusive (mail
    // before that day); both set shows the days between. Decided by
    // mailcore (`search::date_passes`) against each row's `date_raw`.
    property string filterAfter: ""
    property string filterBefore: ""
    // Account-wide FTS mode: `searchRows` are index hits across every folder
    // (newest first, each with folder/folder_id), shown instead of the folder
    // feed. Opening a hit selects its folder and keeps the search; a row
    // action selects the hit's folder first (`searchFolderNeeded`), since
    // every bridge mutation is scoped to the selected folder.
    property bool searching: false
    // Whether deleting `targets` (selectionTargets() shape) destroys them;
    // Main asks the core's `delete_prompt`. The bulk bar and the menus then
    // offer Delete permanently in place of Move to Trash.
    property var deletePermanentFor: targets => false
    readonly property bool bulkDeletePermanent: root.deletePermanentFor(root.selectionTargets())
    readonly property bool menuDeletePermanent: root.combined ? root.menuCombined.delete_is_permanent !== false :
                                                                root.deletePermanentFor(root.searching ? [
                                                                                                             {
                                                                                                                 folder: root.menuFolderPath,
                                                                                                                 uid: root.menuUid
                                                                                                             }
                                                                                                         ] : [root.menuUid])
    property var searchRows: []
    // Similar messages mode: if non-empty, displays the dismissable chip
    property string similarSubject: ""
    // The folder a scoped search is limited to ("" = the whole account): its
    // hits all share one folder, so they get no section headers.
    property string searchFolder: ""
    // A server backfill for the current query is running.
    property bool serverSearching: false
    // `totalCount` is the local cache count; `serverTotal` is the count seen
    // during the last successful IMAP sync. All cached messages are displayed.
    property int totalCount: 0
    property int serverTotal: -1
    // The "Show older" state and whether loading can bring more, decided
    // by mailcore (`feed::older_state`).
    property string olderState: ""
    property bool olderCanLoad: false
    property int limit: 200
    property bool busy: false

    // Checkbox multi-selection (UIDs) + sort state (mirrors the backend's
    // persisted `message_sort_*` settings via Main). Checkboxes stay hidden
    // until `selectionMode` is toggled in the header, so the list reads
    // clean until a bulk action is actually wanted.
    property var selectedKeys: []
    property int selectionVersion: 0
    property string lastClickedKey: ""
    property bool selectionMode: false
    property string sortField: "date"
    property bool sortDescending: true
    // "comfortable" (default) | "compact": compact tightens rows and hides
    // the preview line. Bound to the `list_density` setting via Main.
    property string density: "comfortable"
    // What dragging a row left/right does (`none` = that side is unused).
    // Bound to the `swipe_left_action` / `swipe_right_action` settings.
    property string swipeLeftAction: "none"
    property string swipeRightAction: "none"

    signal messageSelected(int uid)
    signal combinedMessageSelected(var row)
    signal combinedAction(var row, string action)
    signal combinedMoreRequested
    signal searchJump(string folderPath, int uid)
    // A search hit's row action needs its folder selected first (Main).
    signal searchFolderNeeded(string folderPath)
    signal findSimilarRequested(string folderPath, int uid)
    signal clearSimilarRequested
    signal starToggled(int uid)
    signal archiveRequested(int uid)
    signal moveRequested(int uid)
    signal markReadRequested(int uid, bool read)
    signal deleteRequested(int uid)
    signal purgeRequested(int uid)
    // A row was dragged far enough left/right to run `action` on it (Main
    // dispatches it to the same calls the row menu uses).
    signal swipeActionRequested(int uid, string action)
    signal loadOlderRequested
    signal bulkMarkReadRequested(var uids, bool read)
    signal bulkStarRequested(var uids, bool starred)
    signal bulkArchiveRequested(var uids)
    signal bulkMoveRequested(var uids)
    signal bulkDeleteRequested(var uids)
    signal bulkPurgeRequested(var uids)
    signal sortRequested(string field, bool descending)
    signal statusMessage(string text)
    signal errorMessage(string title, string detail)

    readonly property bool hasDateFilter: root.filterAfter !== "" || root.filterBefore !== ""
    readonly property bool hasQuickFilter: !root.combined && (root.filterUnread || root.filterStarred
                                                              || root.filterAttachments || root.hasDateFilter)
    readonly property bool hasAnyFilter: root.filterText !== "" || root.hasQuickFilter
    // Filters only narrow the loaded rows, so older mail stays reachable
    // under them (Flutter shows its Load older row the same way).
    readonly property bool canLoadOlder: root.folderName !== "" && root.olderCanLoad

    // Row actions rebuild the feed, which destroys the delegates. Emitting
    // straight from a delegate's click handler therefore deletes the item
    // whose handler is still running -- a use-after-free that segfaulted the
    // app on delete. Qt.callLater defers the emit until the handler (and, for
    // the context menu, the popup close animation) has unwound.
    function emitLater(sig, uid) {
        Qt.callLater(sig, uid);
    }

    function emitLater2(sig, a, b) {
        Qt.callLater(sig, a, b);
    }

    // Context menu target. The menu lives here, not in the delegate: a popup
    // parented to a row would be destroyed underneath itself as the model
    // rebuilds.
    property int menuUid: -1
    property string menuFolderPath: ""
    property bool menuStarred: false
    property bool menuUnread: false
    property var menuCombined: ({})

    function combinedTarget(m) {
        return {
            account_id: m.account_id,
            folder_id: m.folder_id,
            folder: m.folder,
            uid: m.uid,
            subject: m.subject,
            unread: m.unread,
            starred: m.starred,
            delete_is_permanent: m.delete_is_permanent,
            account_email: m.account_email
        };
    }

    function combinedMenuAction(action) {
        Qt.callLater(root.combinedAction, root.menuCombined, action);
    }

    // The menu's UID, after making sure a search hit's folder is the one the
    // bridge acts on.
    function menuTarget() {
        if (root.searching)
            root.searchFolderNeeded(root.menuFolderPath);
        return root.menuUid;
    }

    // --- swipe ----------------------------------------------------------
    // Dragging a row sideways reveals the configured action and runs it when
    // released past the threshold. The row always snaps back; the action
    // itself (delete confirmation included) is the row menu's, dispatched by
    // Main, so swipe adds no second set of rules.

    function swipeAction(direction) {
        return direction === "left" ? root.swipeLeftAction : root.swipeRightAction;
    }

    function swipeEnabled(direction) {
        var action = root.swipeAction(direction);
        return action !== "" && action !== "none";
    }

    // A search hit acts in its own folder, like the row menu: select that
    // folder first, then run the action after the current handler unwinds.
    function requestSwipe(uid, folderPath, action, model) {
        if (root.combined) {
            Qt.callLater(root.combinedAction, root.combinedTarget(model), action);
            return;
        }
        if (root.searching)
            root.searchFolderNeeded(folderPath);
        Qt.callLater(root.swipeActionRequested, uid, action);
    }

    color: Theme.bg

    // --- selection ------------------------------------------------------

    function isSelected(key) {
        return root.selectedKeys.indexOf(key) !== -1;
    }

    function setSelection(keys) {
        root.selectedKeys = (keys || []).slice();
        root.selectionVersion++;
    }

    function toggleSelection(key) {
        var a = root.selectedKeys.slice();
        var i = a.indexOf(key);
        if (i === -1)
            a.push(key);
        else
            a.splice(i, 1);
        root.lastClickedKey = key;
        root.setSelection(a);
    }

    function clearSelection() {
        if (root.selectedKeys.length === 0)
            return;
        root.setSelection([]);
    }

    // Enter/exit checkbox selection mode. Exiting drops any selection so a
    // stale set can never act on the wrong folder afterwards.
    function setSelectionMode(on) {
        if (root.selectionMode === on)
            return;
        root.selectionMode = on;
        if (!on) {
            root.lastClickedKey = "";
            if (root.selectedKeys.length > 0)
                root.setSelection([]);
        }
    }

    function keysWhere(pred) {
        var out = [];
        for (var i = 0; i < filtered.count; i++) {
            var r = filtered.get(i);
            if (pred(r))
                out.push(r.key);
        }
        return out;
    }

    function selectAll() {
        root.setSelection(root.keysWhere(r => true));
    }

    function selectNone() {
        root.clearSelection();
    }

    function selectUnread() {
        root.setSelection(root.keysWhere(r => r.unread));
    }

    function selectStarred() {
        root.setSelection(root.keysWhere(r => r.starred));
    }

    function invertSelection() {
        root.setSelection(root.keysWhere(r => !root.isSelected(r.key)));
    }

    function indexOfKey(key) {
        for (var i = 0; i < filtered.count; i++) {
            if (filtered.get(i).key === key)
                return i;
        }
        return -1;
    }

    // Shift-click range from the last clicked row to `toKey` (visible order).
    function selectRange(toKey) {
        if (filtered.count === 0)
            return;
        var from = root.indexOfKey(root.lastClickedKey);
        var to = root.indexOfKey(toKey);
        if (from < 0 || to < 0) {
            root.toggleSelection(toKey);
            return;
        }
        var lo = Math.min(from, to);
        var hi = Math.max(from, to);
        var out = root.selectedKeys.slice();
        for (var j = lo; j <= hi; j++) {
            var k = filtered.get(j).key;
            if (out.indexOf(k) === -1)
                out.push(k);
        }
        root.lastClickedKey = toKey;
        root.setSelection(out);
    }

    function toggleSelectAll() {
        if (root.isAllSelected())
            root.clearSelection();
        else
            root.selectAll();
    }

    function isAllSelected() {
        if (filtered.count === 0)
            return false;
        // Depend on the version so header/rows re-evaluate on every change.
        if (root.selectionVersion < 0)
            return false;
        for (var i = 0; i < filtered.count; i++) {
            if (!root.isSelected(filtered.get(i).key))
                return false;
        }
        return true;
    }

    function isNoneSelected() {
        if (root.selectionVersion < 0)
            return true;
        return root.selectedKeys.length === 0;
    }

    function isPartialSelected() {
        return !root.isNoneSelected() && !root.isAllSelected();
    }

    // The rows the checkbox set is drawn from, keyed like `displayRow`.
    function sourceByKey() {
        var out = {};
        if (root.combined) {
            var combined = root.messages || [];
            for (var c = 0; c < combined.length; c++)
                out[combined[c].folder_id + ":" + combined[c].uid] = combined[c];
        } else if (root.searching) {
            var hits = root.searchRows || [];
            for (var i = 0; i < hits.length; i++)
                out[hits[i].folder_id + ":" + hits[i].uid] = hits[i];
        } else {
            var src = root.messages || [];
            for (var j = 0; j < src.length; j++)
                out[String(src[j].uid)] = src[j];
        }
        return out;
    }

    // Drop checkbox keys the feed no longer carries (folder switch, delete,
    // move, sync expunge). Kept rows stay selected so mark/star can chain.
    function pruneSelection() {
        if (root.selectedKeys.length === 0)
            return;
        var live = root.sourceByKey();
        var kept = root.selectedKeys.filter(k => live[k] !== undefined);
        if (kept.length !== root.selectedKeys.length)
            root.setSelection(kept);
    }

    // What the bulk signals carry: plain UIDs in a folder, {folder, uid}
    // for search hits (Main runs those folder by folder).
    function selectionTargets() {
        var byKey = root.sourceByKey();
        var out = [];
        for (var i = 0; i < root.selectedKeys.length; i++) {
            var m = byKey[root.selectedKeys[i]];
            if (m === undefined)
                continue;
            out.push(root.searching ? {
                                          folder: m.folder,
                                          uid: m.uid
                                      } : m.uid);
        }
        return out;
    }

    // True when every selected row is starred (drives the Star/Unstar label).
    function selectionAllStarred() {
        if (root.selectedKeys.length === 0)
            return false;
        if (root.selectionVersion < 0)
            return false;
        var byKey = root.sourceByKey();
        for (var j = 0; j < root.selectedKeys.length; j++) {
            var m = byKey[root.selectedKeys[j]];
            if (m === undefined || !m.starred)
                return false;
        }
        return true;
    }

    // --- sorting --------------------------------------------------------

    function sortLabel() {
        var arrow = root.sortDescending ? "↓" : "↑";
        if (root.sortField === "from")
            return qsTr("From %1").arg(arrow);
        if (root.sortField === "subject")
            return qsTr("Subject %1").arg(arrow);
        return qsTr("Date %1").arg(arrow);
    }

    function sortTick(field, descending) {
        return (root.sortField === field && root.sortDescending === descending) ? "✓ " : "";
    }

    function filterTick(on) {
        return on ? "✓ " : "";
    }

    // The rows the list filters keep: the quick filters AND-ed with the
    // short typed filter, decided by mailcore (`search::list_filter`).
    function listFilter(text) {
        return {
            unread: root.filterUnread,
            starred: root.filterStarred,
            attachments: root.filterAttachments,
            after: root.filterAfter,
            before: root.filterBefore,
            text: text
        };
    }

    // Search hits are few and already matched by their query, so they go
    // over as rows with no text.
    function keptHits(rows) {
        if (!root.hasQuickFilter || !root.backend)
            return rows;
        var kept = JSON.parse(root.backend.list_filter_keep(JSON.stringify(root.listFilter("")), JSON.stringify(rows)));
        if (!kept)
            return rows;
        return kept.map(i => rows[i]);
    }

    // The folder's rows are read by the core from the cache: only the
    // filter goes over, and the uids it keeps come back.
    function keptMessages(rows, text) {
        if ((!root.hasQuickFilter && text === "") || !root.backend)
            return rows;
        var kept = JSON.parse(root.backend.list_filter_uids(root.backend.current_folder_id, JSON.stringify(root.listFilter(
                                                                                                               text))));
        if (!kept)
            return rows;
        var keep = {};
        for (var i = 0; i < kept.length; i++)
            keep[kept[i]] = true;
        return rows.filter(m => keep[m.uid] === true);
    }

    // The words for the active date filter, phrased once by mailcore.
    function dateLabel() {
        if (!root.hasDateFilter || !root.backend)
            return "";
        return root.backend.date_filter_label(root.filterAfter, root.filterBefore);
    }

    // A named preset (`today` | `week` | `month` | `older_month`) resolved
    // by mailcore against today.
    function applyDatePreset(preset) {
        if (!root.backend)
            return;
        var r = JSON.parse(root.backend.date_preset_range_json(preset));
        root.filterAfter = r.after || "";
        root.filterBefore = r.before || "";
    }

    // Only the roles a row actually draws. `sender` is the sent display
    // name, falling back to the address for mail without one (and for
    // search hits, whose feed carries no name). `key` is the ModelSync identity:
    // plain UIDs in folder mode, folder-scoped keys for search hits (the
    // same UID can hit in several folders at once). Always a string: the
    // model is shared between modes and ListModel roles are typed by first
    // assignment (mixed Number/String logs "Can't assign to existing role").
    function displayRow(m) {
        return {
            key: m.key !== undefined ? String(m.key) : String(m.uid),
            uid: m.uid,
            folder: m.folder || "",
            folder_id: m.folder_id === undefined ? -1 : m.folder_id,
            account_id: m.account_id === undefined ? -1 : m.account_id,
            account_email: m.account_email || "",
            delete_is_permanent: m.delete_is_permanent !== false,
            subject: m.subject,
            from: m.from,
            sender: (m.from_name || "") !== "" ? m.from_name : m.from,
            date: root.displayDate(m),
            date_raw: m.date_raw || "",
            snippet: m.snippet,
            unread: m.unread,
            starred: m.starred,
            has_attachments: m.has_attachments === true,
            initials: m.initials || "",
            avatar_light: m.avatar_light || "",
            avatar_dark: m.avatar_dark || ""
        };
    }

    // A feed date is a clock time or a date except for one case, which is a
    // word. mailcore is Qt-free and has no catalogue, so it flags that case
    // in `date_key` and the word is translated here (see feed::ShortDate).
    function displayDate(m) {
        return m.date_key === "yesterday" ? qsTr("Yesterday") : m.date;
    }

    // Empty states, distinguishing "still looking" from "nothing matched"
    // and from "nothing here" — mailcore's words (`search::empty_list_text`),
    // the same the native list shows.
    function emptyText() {
        if (!root.backend)
            return "";
        // The combined list is local only: a query there is a finished search.
        if (root.combined)
            return root.backend.empty_list_text(root.filterText !== "", false, false, 0, root.filterText);
        return root.backend.empty_list_text(root.searching, root.serverSearching, root.hasQuickFilter, (root.searchRows
                                                                                                        || []).length,
                                            root.filterText);
    }

    function rebuildFiltered() {
        filterTimer.stop();
        var rows = [];
        if (root.combined) {
            var combined = root.messages || [];
            for (var c = 0; c < combined.length; c++) {
                var combinedRow = root.displayRow(combined[c]);
                combinedRow.key = combined[c].folder_id + ":" + combined[c].uid;
                rows.push(combinedRow);
            }
            root.scrollRestoring = true;
            ModelSync.sync(filtered, rows, "key");
            root.scrollRestoring = false;
            root.restoreScroll();
            return;
        }
        if (root.searching) {
            // The feed arrives grouped by folder for the section headers
            // (mailcore `feed::search_json`): folders in the order of their
            // newest hit, newest first inside each.
            var hits = root.keptHits(root.searchRows || []);
            for (var i = 0; i < hits.length; i++) {
                // Keyed on the row built here: the hits are Main's
                // `searchRows` objects, which this list does not own.
                var row = root.displayRow(hits[i]);
                row.key = hits[i].folder_id + ":" + hits[i].uid;
                rows.push(row);
            }
            ModelSync.sync(filtered, rows, "key");
            return;
        }
        var src = root.keptMessages(root.messages || [], root.filterText);
        for (var j = 0; j < src.length; j++)
            rows.push(root.displayRow(src[j]));
        // In place: clearing the model destroyed and rebuilt every delegate on
        // every click, including the one whose mouse handler was still running.
        // The row shuffle scrolls the view as a side effect; it must not
        // overwrite the remembered position it is about to restore.
        root.scrollRestoring = true;
        ModelSync.sync(filtered, rows, "uid");
        root.scrollRestoring = false;
        root.restoreScroll();
    }

    // Scroll memory per folder: the top visible row (by UID) and how far past
    // its top the view sits. The list comes back where it was after the
    // reader took its place (medium/narrow layouts hide the list), after a
    // feed rebuild (delete, mark read, new mail, load older) and on returning
    // to a folder. Anchored on a UID rather than a pixel offset, so rows that
    // appear above or vanish do not shift what the user was looking at; a
    // deleted anchor falls back to the row now at its index. A list resting
    // at the very top stays there, so new mail shows.
    property var scrollMemory: ({})
    property bool scrollRestoring: false

    function rememberScroll() {
        if (root.scrollRestoring || !root.visible || root.searching || root.folderName === "" || filtered.count === 0)
            return;
        var idx = list.indexAt(0, list.contentY);
        if (idx < 0)
            return;
        var item = list.itemAtIndex(idx);
        root.scrollMemory[root.folderName] = {
            uid: filtered.get(idx).uid,
            key: filtered.get(idx).key,
            index: idx,
            offset: item ? list.contentY - item.y : 0,
            atTop: list.atYBeginning
        };
    }

    function restoreScroll() {
        if (root.searching || filtered.count === 0)
            return;
        var mem = root.scrollMemory[root.folderName];
        root.scrollRestoring = true;
        if (mem === undefined || mem.atTop) {
            list.positionViewAtBeginning();
        } else {
            var idx = root.combined ? root.indexOfKey(mem.key) : root.indexOfUid(mem.uid);
            var offset = mem.offset;
            if (idx < 0) {
                idx = Math.min(mem.index, filtered.count - 1);
                offset = 0;
            }
            list.positionViewAtIndex(idx, ListView.Beginning);
            var maxY = list.originY + Math.max(0, list.contentHeight - list.height);
            list.contentY = Math.min(list.contentY + offset, maxY);
        }
        root.scrollRestoring = false;
    }

    function indexOfUid(uid) {
        for (var i = 0; i < filtered.count; i++) {
            if (filtered.get(i).uid === uid)
                return i;
        }
        return -1;
    }

    // Move selection by one row (keyboard navigation from Main). In search
    // mode rows belong to foreign folders, so stepping jumps instead of
    // selecting in place.
    function step(delta) {
        if (filtered.count === 0)
            return;
        if (root.combined) {
            var at = root.indexOfKey(root.combinedCursorKey);
            var to = at < 0 ? 0 : Math.max(0, Math.min(filtered.count - 1, at + delta));
            root.combinedCursorKey = filtered.get(to).key;
            list.positionViewAtIndex(to, ListView.Contain);
            return;
        }
        if (root.searching) {
            var k = 0;
            for (var i = 0; i < filtered.count; i++) {
                if (filtered.get(i).uid === root.currentUid) {
                    k = i;
                    break;
                }
            }
            var next = Math.max(0, Math.min(filtered.count - 1, k + delta));
            var row = filtered.get(next);
            root.searchJump(row.folder, row.uid);
            list.positionViewAtIndex(next, ListView.Contain);
            return;
        }
        var at = root.indexOfUid(root.currentUid);
        var following = at < 0 ? 0 : Math.max(0, Math.min(filtered.count - 1, at + delta));
        root.messageSelected(filtered.get(following).uid);
    }

    // Open the combined row under the keyboard cursor (Return, from Main).
    function openCursor() {
        var at = root.indexOfKey(root.combinedCursorKey);
        if (root.combined && at >= 0)
            root.combinedMessageSelected(root.combinedTarget(filtered.get(at)));
    }

    ListModel {
        id: filtered
    }

    onMessagesChanged: {
        root.pruneSelection();
        root.scheduleRebuild();
    }
    // Filter inputs hit the core per keystroke/toggle (`list_filter_uids`
    // reads every cached row of the folder), so they wait out a short
    // debounce instead of rebuilding on every press.
    onFilterTextChanged: root.scheduleFilterRebuild()
    onFilterUnreadChanged: root.scheduleFilterRebuild()
    onFilterStarredChanged: root.scheduleFilterRebuild()
    onFilterAttachmentsChanged: root.scheduleFilterRebuild()
    onFilterAfterChanged: root.scheduleFilterRebuild()
    onFilterBeforeChanged: root.scheduleFilterRebuild()
    onSearchRowsChanged: {
        root.pruneSelection();
        root.scheduleRebuild();
    }
    onVisibleChanged: {
        if (root.visible)
            Qt.callLater(root.restoreScroll);
    }
    onSearchingChanged: {
        // A checkbox set belongs to the list it was made in: carried across,
        // its keys would point at the wrong rows.
        root.setSelectionMode(false);
        root.scheduleRebuild();
    }
    onCombinedChanged: {
        root.combinedCursorKey = "";
        root.setSelectionMode(false);
        root.scheduleRebuild();
    }

    // Coalesced: a reload plus a filter keystroke in the same tick should cost
    // one rebuild, not two, and never one while a click handler is unwinding.
    function scheduleRebuild() {
        Qt.callLater(root.rebuildFiltered);
    }

    // Debounced: typing or toggling filters restarts a short timer, so a
    // burst of keystrokes pays for one core filter read (newest wins).
    Timer {
        id: filterTimer
        interval: 150
        repeat: false
        onTriggered: root.rebuildFiltered()
    }

    function scheduleFilterRebuild() {
        filterTimer.restart();
    }

    // Throttled: a flick fires contentY per pixel; remembering the position
    // on each one costs indexAt/itemAtIndex every time. The timer coalesces
    // the burst and the folder guard stops a deferred write landing under a
    // new folder's name after a switch.
    property string pendingScrollFolder: ""
    Timer {
        id: scrollTimer
        interval: 80
        repeat: false
        onTriggered: {
            if (root.pendingScrollFolder !== root.folderName)
                return;
            root.rememberScroll();
        }
    }

    function requestRememberScroll() {
        if (root.scrollRestoring)
            return;
        root.pendingScrollFolder = root.folderName;
        scrollTimer.restart();
    }

    Column {
        anchors.fill: parent

        // Header: selection toggle, which folder, how many, sort + select menus.
        Rectangle {
            id: headerBar
            objectName: "messageListHeader"
            width: parent.width
            implicitHeight: headerCol.implicitHeight
            color: Theme.bgAlt
            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                color: Theme.border
            }

            Column {
                id: headerCol
                width: parent.width

                RowLayout {
                    width: parent.width
                    height: Math.max(Theme.controlHeight, implicitHeight) + 6
                    spacing: 2

                    // Selection-mode toggle: checkboxes stay out of the way
                    // until bulk actions are actually wanted.
                    IconButton {
                        visible: !root.combined
                        Layout.leftMargin: Theme.xs
                        text: root.selectionMode ? Icons.checkBox : Icons.checkBoxBlank
                        iconFont: true
                        fontSize: Theme.fontSmall
                        active: root.selectionMode
                        tooltip: root.selectionMode ? qsTr("Hide selection checkboxes") : qsTr("Select messages")
                        onClicked: root.setSelectionMode(!root.selectionMode)
                    }

                    // Tri-state page checkbox (custom-drawn: a real CheckBox
                    // breaks its `checked` binding on the first click and then
                    // ignores programmatic select-all/clear).
                    Item {
                        Layout.preferredWidth: root.selectionMode ? Math.round(30 * Theme.uiScale) : 0
                        Layout.fillHeight: true
                        visible: root.selectionMode
                        Rectangle {
                            anchors.centerIn: parent
                            width: Theme.checkSize
                            height: Theme.checkSize
                            radius: Theme.xs
                            color: root.isAllSelected() ? Theme.accent : root.isNoneSelected() ? Theme.bg : Theme.bg
                            border.width: 1
                            border.color: root.isNoneSelected() ? Theme.border : Theme.accent
                            Text {
                                anchors.centerIn: parent
                                visible: root.isAllSelected()
                                text: Icons.done
                                font.family: Icons.fontFamily
                                color: Theme.accentText
                                font.pixelSize: Theme.fontSmall
                                font.bold: true
                            }
                            Text {
                                anchors.centerIn: parent
                                visible: root.isPartialSelected()
                                text: "—"
                                color: Theme.accent
                                font.pixelSize: Theme.fontSmall
                                font.bold: true
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            onClicked: root.toggleSelectAll()
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: root.similarSubject !== "" ? qsTr("Similar messages") : root.searching ? qsTr(
                                                                                                           "Search results") :
                                                                                                       root.folderName
                                                                                                       === "" ? qsTr(
                                                                                                                    "Messages") :
                                                                                                                root.folderName
                        color: Theme.text
                        font.pixelSize: Theme.fontBase
                        font.bold: true
                        elide: Text.ElideRight
                    }
                    Label {
                        Layout.maximumWidth: Math.max(0, headerBar.width * 0.32)
                        elide: Text.ElideRight
                        text: root.similarSubject !== "" ? qsTr("%n result(s)", "", filtered.count) : root.searching ? (
                                                                                                                           root.searchFolder
                                                                                                                           !== "" ? qsTr(
                                                                                                                                        "%n result(s) in %1",
                                                                                                                                        "", filtered.count).arg(
                                                                                                                                        root.searchFolder) :
                                                                                                                                    qsTr("%n result(s) across this account",
                                                                                                                                         "", filtered.count)) :
                                                                                                                       !root.hasAnyFilter
                                                                                                                       ? qsTr("%1").arg(
                                                                                                                             filtered.count) :
                                                                                                                         qsTr("%1 of %2").arg(
                                                                                                                             filtered.count).arg(
                                                                                                                             root.messages
                                                                                                                             ? root.messages.length :
                                                                                                                               0)
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSmall
                    }
                    IconButton {
                        visible: !root.combined
                        text: Icons.filterList
                        iconFont: true
                        fontSize: Theme.fontSmall
                        active: root.hasQuickFilter
                        tooltip: root.hasQuickFilter ? qsTr("Filter: active") : qsTr("Filter messages")
                        onClicked: filterMenu.popup()
                    }
                    IconButton {
                        visible: !root.searching && (!root.combined || root.filterText === "")
                        text: Icons.sort
                        iconFont: true
                        fontSize: Theme.fontSmall
                        tooltip: qsTr("Sort: %1").arg(root.sortLabel())
                        onClicked: sortMenu.popup()
                    }
                    Label {
                        visible: !root.searching && (!root.combined || root.filterText === "") && !root.selectionMode
                                 && headerBar.width >= 220 * Theme.uiScale
                        text: root.sortLabel()
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontTiny
                        MouseArea {
                            anchors.fill: parent
                            onClicked: sortMenu.popup()
                        }
                    }
                    IconButton {
                        Layout.rightMargin: Theme.sm
                        visible: root.selectionMode
                        text: Icons.expandMore
                        iconFont: true
                        fontSize: Theme.fontSmall
                        tooltip: qsTr("Select messages")
                        onClicked: selectMenu.popup()
                    }
                }

                // Dismissable chip for "Find similar" search
                Rectangle {
                    visible: root.similarSubject !== ""
                    width: parent.width
                    height: visible ? Math.round(28 * Theme.uiScale) : 0
                    color: "transparent"

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.sm
                        anchors.rightMargin: Theme.sm
                        spacing: Theme.xs

                        Rectangle {
                            Layout.fillWidth: false
                            Layout.maximumWidth: parent.width
                            height: Math.round(24 * Theme.uiScale)
                            radius: Math.round(12 * Theme.uiScale)
                            color: Theme.selected
                            border.color: Theme.accent
                            border.width: 1

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: Theme.sm
                                anchors.rightMargin: Theme.xs
                                spacing: Theme.xs

                                Label {
                                    text: Icons.search
                                    font.family: Icons.fontFamily
                                    font.pixelSize: Theme.fontTiny
                                    color: Theme.accent
                                }
                                Label {
                                    Layout.maximumWidth: Math.round(260 * Theme.uiScale)
                                    text: qsTr("Similar to: %1").arg(root.similarSubject)
                                    color: Theme.text
                                    font.pixelSize: Theme.fontSmall
                                    elide: Text.ElideRight
                                }
                                IconButton {
                                    width: Math.round(18 * Theme.uiScale)
                                    height: Math.round(18 * Theme.uiScale)
                                    fontSize: Theme.fontTiny
                                    text: Icons.close
                                    iconFont: true
                                    contentColor: Theme.textMuted
                                    tooltip: qsTr("Clear similar search")
                                    onClicked: root.clearSimilarRequested()
                                }
                            }
                        }
                        Item {
                            Layout.fillWidth: true
                        }
                    }
                }

                // Bulk bar: Roundcube-style actions for the checkbox set.
                BulkActionBar {
                    visible: root.selectionMode && root.selectedKeys.length > 0
                    width: parent.width
                    selectedCount: root.selectedKeys.length
                    allStarred: root.selectionAllStarred()
                    deletePermanent: root.bulkDeletePermanent
                    onClearRequested: root.clearSelection()
                    onMarkReadRequested: root.emitLater2(root.bulkMarkReadRequested, root.selectionTargets(), true)
                    onMarkUnreadRequested: root.emitLater2(root.bulkMarkReadRequested, root.selectionTargets(), false)
                    onToggleStarRequested: root.emitLater2(root.bulkStarRequested, root.selectionTargets(),
                                                           !root.selectionAllStarred())
                    onArchiveRequested: {
                        var uids = root.selectionTargets();
                        Qt.callLater(root.bulkArchiveRequested, uids);
                    }
                    onMoveRequested: {
                        var uids = root.selectionTargets();
                        Qt.callLater(root.bulkMoveRequested, uids);
                    }
                    onDeleteRequested: {
                        var uids = root.selectionTargets();
                        Qt.callLater(root.bulkDeleteRequested, uids);
                    }
                    onMoreRequested: bulkMenu.popup()
                }
            }
        }

        ListView {
            id: list
            width: parent.width
            height: parent.height - headerBar.implicitHeight - (loadOlderBar.visible ? loadOlderBar.implicitHeight : 0)
            clip: true
            model: filtered
            boundsBehavior: Flickable.StopAtBounds
            cacheBuffer: Math.round(900 * Theme.uiScale)
            onContentYChanged: root.requestRememberScroll()
            // Account-wide hits live in many folders: one header per folder.
            section.property: root.searching && root.searchFolder === "" ? "folder" : ""
            section.delegate: Rectangle {
                required property string section
                width: list.width
                height: Math.round(24 * Theme.uiScale)
                color: Theme.bgAlt
                Label {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.sm
                    anchors.rightMargin: Theme.sm
                    verticalAlignment: Text.AlignVCenter
                    text: parent.section
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSmall
                    font.bold: true
                    elide: Text.ElideRight
                }
            }
            ScrollBar.vertical: ScrollBar {
                policy: ScrollBar.AsNeeded
            }
            ScrollWheel {
                wheelStep: 240
            }

            delegate: Item {
                id: row
                width: list.width
                height: root.density === "compact" ? Math.round((root.combined ? 70 : 58) * Theme.uiScale) :
                                                     Theme.listItemHeight

                required property int index
                required property var model

                // Search hits span folders: a UID is only unique within one.
                readonly property bool current: root.combined ? row.model.key === root.combinedCursorKey :
                                                                row.model.uid === root.currentUid && (!root.searching
                                                                                                      || row.model.folder
                                                                                                      === root.folderName)
                readonly property bool checked: root.selectionVersion >= 0 && root.isSelected(row.model.key)

                // Swipe state: the fixed MouseArea below tracks the drag and
                // this offset moves only the row's visuals, so the pointer
                // never chases a moving hit area.
                property real swipeOffset: 0
                property bool swipeDragging: false
                property bool swipeConsumed: false
                readonly property string swipeCueAction: row.swipeOffset < 0 ? root.swipeLeftAction : row.swipeOffset
                                                                               > 0 ? root.swipeRightAction : ""
                readonly property int swipeLimit: Math.min(Math.round(row.width * 0.6), Math.round(140 * Theme.uiScale))
                readonly property int swipeThreshold: Math.round(72 * Theme.uiScale)

                function finishSwipe() {
                    var direction = row.swipeOffset < 0 ? "left" : "right";
                    var action = root.swipeAction(direction);
                    var passed = Math.abs(row.swipeOffset) >= row.swipeThreshold && action !== "none";
                    var uid = row.model.uid;
                    var folderPath = row.model.folder !== undefined ? row.model.folder : root.folderName;
                    row.swipeDragging = false;
                    row.swipeOffset = 0;
                    if (passed)
                        root.requestSwipe(uid, folderPath, action, row.model);
                }

                // The action cue behind the row: it appears on the side the
                // row uncovers and moves with no content of its own.
                Rectangle {
                    anchors.fill: parent
                    visible: row.swipeCueAction !== "" && row.swipeCueAction !== "none"
                    color: Theme.bgAlt
                }
                // On the side the row uncovers: left edge for a right swipe.
                Row {
                    anchors.verticalCenter: parent.verticalCenter
                    x: row.swipeOffset > 0 ? Theme.md : row.width - width - Theme.md
                    spacing: Theme.xs
                    visible: row.swipeCueAction !== "" && row.swipeCueAction !== "none"
                    Label {
                        text: SwipeActions.icon(row.swipeCueAction)
                        font.family: Icons.fontFamily
                        color: SwipeActions.color(row.swipeCueAction)
                        font.pixelSize: Theme.fontBase
                    }
                    Label {
                        text: SwipeActions.label(row.swipeCueAction)
                        color: SwipeActions.color(row.swipeCueAction)
                        font.pixelSize: Theme.fontSmall
                    }
                }

                // Shifts the row's background and content together; it
                // eases back to 0 once the drag ends.
                Translate {
                    id: swipeShift
                    x: row.swipeOffset
                    Behavior on x {
                        enabled: !row.swipeDragging
                        NumberAnimation {
                            duration: 140
                            easing.type: Easing.OutCubic
                        }
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    color: row.checked ? Theme.selected : row.current ? Theme.selected : hoverArea.containsMouse
                                                                        ? Theme.hover : "transparent"
                    transform: swipeShift

                    // Accent bar marks the selected row without relying on
                    // ListView.isCurrentItem (which is only valid on the
                    // delegate root and silently did nothing in children).
                    Rectangle {
                        width: 3
                        height: parent.height
                        color: Theme.accent
                        visible: row.current || row.checked
                    }
                    Rectangle {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: 1
                        color: Theme.border
                        opacity: 0.6
                    }
                }

                MouseArea {
                    id: hoverArea
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    property real pressX: 0
                    onPressed: mouse => {
                        hoverArea.pressX = mouse.x;
                        row.swipeDragging = false;
                        row.swipeConsumed = false;
                    }
                    onPositionChanged: mouse => {
                        if (!(hoverArea.pressedButtons & Qt.LeftButton) || root.selectionMode)
                            return;
                        var dx = mouse.x - hoverArea.pressX;
                        if (!row.swipeDragging) {
                            if (Math.abs(dx) < Math.round(12 * Theme.uiScale))
                                return;
                            if (!root.swipeEnabled(dx < 0 ? "left" : "right"))
                                return;
                            row.swipeDragging = true;
                        }
                        row.swipeOffset = Math.max(-row.swipeLimit, Math.min(row.swipeLimit, dx));
                    }
                    onReleased: {
                        if (row.swipeDragging) {
                            row.swipeConsumed = true;
                            row.finishSwipe();
                        }
                    }
                    onCanceled: {
                        row.swipeConsumed = row.swipeDragging;
                        row.swipeDragging = false;
                        row.swipeOffset = 0;
                    }
                    onClicked: mouse => {
                        if (row.swipeConsumed) {
                            row.swipeConsumed = false;
                            return;
                        }
                        if (mouse.button === Qt.RightButton) {
                            root.menuUid = row.model.uid;
                            root.menuFolderPath = row.model.folder !== undefined ? row.model.folder : root.folderName;
                            root.menuStarred = row.model.starred;
                            root.menuUnread = row.model.unread;
                            root.menuCombined = root.combinedTarget(row.model);
                            rowMenu.popup();
                        } else if (root.combined) {
                            root.emitLater(root.combinedMessageSelected, root.combinedTarget(row.model));
                        } else if (mouse.modifiers & Qt.ControlModifier) {
                            if (!root.selectionMode)
                                root.setSelectionMode(true);
                            root.toggleSelection(row.model.key);
                        } else if (mouse.modifiers & Qt.ShiftModifier) {
                            if (!root.selectionMode)
                                root.setSelectionMode(true);
                            root.selectRange(row.model.key);
                            if (!root.searching)
                                root.emitLater(root.messageSelected, row.model.uid);
                        } else if (root.searching) {
                            root.lastClickedKey = row.model.key;
                            root.emitLater2(root.searchJump, row.model.folder, row.model.uid);
                        } else {
                            root.lastClickedKey = row.model.key;
                            root.emitLater(root.messageSelected, row.model.uid);
                        }
                    }
                }

                // Tight at the pane edge so sender and subject keep every
                // pixel: narrow side margins, small avatar, small gaps.
                Row {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.xs
                    anchors.rightMargin: Theme.xs
                    anchors.topMargin: Theme.xs
                    anchors.bottomMargin: Theme.xs
                    spacing: Theme.xs
                    transform: swipeShift

                    // Avatar slot: in selection mode the checkbox takes the
                    // avatar's place instead of a column of its own, so the
                    // sender/subject keep their width. Custom-drawn so
                    // programmatic select-all/clear always reflects (see header).
                    // The avatar sits at the top of the row; the paperclip
                    // below it (not inline before the text) marks attachments.
                    Item {
                        id: checkCell
                        width: Math.round(28 * Theme.uiScale)
                        height: parent.height
                        z: 1

                        Avatar {
                            id: avatar
                            anchors.top: parent.top
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.topMargin: Math.max(0, textCell.y) + 2
                            visible: !root.selectionMode
                            implicitWidth: Math.round(26 * Theme.uiScale)
                            implicitHeight: Math.round(26 * Theme.uiScale)
                            badge: row.model
                        }
                        Rectangle {
                            anchors.top: parent.top
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.topMargin: Math.max(0, textCell.y) + 4
                            visible: root.selectionMode
                            width: Theme.checkSize
                            height: Theme.checkSize
                            radius: Theme.xs
                            color: row.checked ? Theme.accent : Theme.bg
                            border.width: 1
                            border.color: row.checked ? Theme.accent : hoverArea.containsMouse ? Theme.accent :
                                                                                                 Theme.border

                            Text {
                                anchors.centerIn: parent
                                visible: row.checked
                                text: Icons.done
                                font.family: Icons.fontFamily
                                color: Theme.accentText
                                font.pixelSize: Theme.fontSmall
                                font.bold: true
                            }
                        }
                        // Attachment cue under the avatar, not inline before
                        // the text: the sender/subject keep the full width.
                        // The gap scales with the interface like the avatar
                        // and the glyph it separates (unlike layout spacing,
                        // which stays put): a fixed gap collapses visually
                        // at 125/150%.
                        Label {
                            anchors.top: avatar.bottom
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.topMargin: Math.round(6 * Theme.uiScale)
                            text: Icons.attachFile
                            font.family: Icons.fontFamily
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontTiny
                            visible: row.model.has_attachments
                        }
                        // Unread marker as a badge on the avatar's corner, not
                        // a column of its own: the row starts at the pane edge.
                        Rectangle {
                            x: avatar.x - 1
                            y: avatar.y - 1
                            width: 10
                            height: 10
                            radius: 5
                            color: Theme.accent
                            border.width: 2
                            border.color: Theme.bg
                            visible: row.model.unread && !root.selectionMode
                        }
                        MouseArea {
                            anchors.fill: parent
                            enabled: root.selectionMode
                            onClicked: root.toggleSelection(row.model.key)
                        }
                    }

                    Column {
                        id: textCell
                        width: parent.width - checkCell.width - Theme.xs * 3
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Math.max(2, Math.round(1.5 * Theme.uiScale))

                        Row {
                            id: fromRow
                            width: parent.width
                            spacing: Theme.xs
                            // Cue glyphs render at the scaled tiny font, so
                            // their cells scale too; the sender takes exactly
                            // what the visible cells and gaps leave over.
                            readonly property int cueWidth: Math.round(14 * Theme.uiScale)
                            // The sent display name (address only where the
                            // mail carries none), always with the compact
                            // date at the top right.
                            Label {
                                text: row.model.sender || row.model.from || qsTr("(unknown sender)")
                                color: Theme.text
                                font.pixelSize: Theme.fontBase
                                font.bold: row.model.unread
                                elide: Text.ElideRight
                                width: Math.max(0, parent.width - dateLabel.width - Theme.xs - (row.model.starred
                                                                                                ? fromRow.cueWidth
                                                                                                  + Theme.xs : 0))
                            }
                            // Passive starred cue (the toggle lives in the row
                            // menu now, so a starred row still reads starred).
                            Label {
                                text: row.model.starred ? Icons.star : ""
                                font.family: Icons.fontFamily
                                color: Theme.star
                                font.pixelSize: Theme.fontTiny
                                width: fromRow.cueWidth
                                visible: row.model.starred
                            }
                            Label {
                                id: dateLabel
                                text: row.model.date
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontTiny
                                width: Math.min(implicitWidth, parent.width * 0.45)
                                elide: Text.ElideRight
                                horizontalAlignment: Text.AlignRight
                            }
                        }
                        // Subject row: the text yields to the ⋮ menu, which
                        // sits one line below the date at the same edge.
                        Row {
                            width: parent.width
                            spacing: Theme.xs
                            Label {
                                text: row.model.subject
                                anchors.verticalCenter: parent.verticalCenter
                                // Full text colour like the sender line (and
                                // the Flutter row): unread reads bold, not dim.
                                color: Theme.text
                                font.pixelSize: Theme.fontBase
                                font.bold: row.model.unread
                                elide: Text.ElideRight
                                // The ⋮ slot is always reserved, so revealing
                                // the button on hover reflows nothing.
                                width: Math.max(0, parent.width - Theme.miniButton - Theme.xs)
                            }
                            // Row actions menu (⋮), opening the same menu as
                            // right-click: mark read/unread, star, archive,
                            // move, trash, purge (plus Open in search mode).
                            // Always visible, like the Flutter row — no
                            // hover-reveal, so it is always reachable and
                            // nothing ever reflows.
                            IconButton {
                                id: moreButton
                                width: Theme.miniButton
                                height: Theme.miniButton
                                fontSize: Theme.fontBase
                                text: Icons.moreVert
                                iconFont: true
                                contentColor: Theme.textMuted
                                tooltip: qsTr("Message actions")
                                onClicked: {
                                    root.menuUid = row.model.uid;
                                    root.menuFolderPath = row.model.folder !== undefined ? row.model.folder :
                                                                                           root.folderName;
                                    root.menuStarred = row.model.starred;
                                    root.menuUnread = row.model.unread;
                                    root.menuCombined = root.combinedTarget(row.model);
                                    rowMenu.popup();
                                }
                            }
                        }
                        Row {
                            visible: root.combined || root.density !== "compact"
                            width: parent.width
                            spacing: Theme.xs
                            Label {
                                id: accountLabel
                                visible: root.combined
                                text: row.model.account_email
                                width: visible ? Math.min(implicitWidth, parent.width * 0.45) : 0
                                color: Theme.accent
                                font.pixelSize: Theme.fontSmall
                                elide: Text.ElideRight
                            }
                            Label {
                                visible: root.density !== "compact"
                                text: row.model.snippet
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSmall
                                elide: Text.ElideRight
                                maximumLineCount: 1
                                width: Math.max(0, parent.width - accountLabel.width - (accountLabel.visible ? Theme.xs :
                                                                                                               0))
                            }
                        }
                    }
                }
            }
        }

        // One batch (200) per press: the newest server mail the cache lacks.
        // Only shown when older mail remains or when the server has not been checked.
        // The combined list reuses it as "Show more": one more local page.
        Rectangle {
            id: loadOlderBar
            width: parent.width
            // Hidden for an empty folder the server agrees is empty: the
            // list's own empty text says so.
            implicitHeight: (root.combined ? root.combinedHasMore : root.folderName !== "" && root.olderState !== ""
                                             && root.olderState !== "empty") ? Math.max(56, Theme.controlHeight + 2
                                                                                        * Theme.xs) : 0
            visible: implicitHeight > 0
            color: Theme.bgAlt
            clip: true
            Rectangle {
                anchors.top: parent.top
                width: parent.width
                height: 1
                color: Theme.border
            }
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.md
                anchors.rightMargin: Theme.md
                spacing: Theme.sm
                Label {
                    id: olderStatus
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    elide: Text.ElideRight
                    // mailcore's words (`feed::older_label`), as on Android.
                    text: {
                        if (root.combined)
                            return qsTr("%1 of %2 shown").arg((root.messages || []).length).arg(root.combinedTotal);
                        if (root.folderName === "" || !root.backend)
                            return "";
                        return root.backend.older_label(root.totalCount, root.serverTotal, root.hasAnyFilter);
                    }
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSmall
                    maximumLineCount: 1
                }
                AppButton {
                    id: loadOlderButton
                    Layout.alignment: Qt.AlignVCenter
                    visible: root.combined || root.canLoadOlder
                    text: root.combined ? qsTr("Show more") : root.busy ? qsTr("Loading…") : (root.olderState
                                                                                              === "unchecked" ? qsTr(
                                                                                                                    "Check server") :
                                                                                                                qsTr("Load older"))
                    enabled: root.combined || !root.busy
                    onClicked: root.combined ? root.combinedMoreRequested() : root.loadOlderRequested()
                }
            }
        }
    }

    AppMenu {
        id: rowMenu

        // Search hits belong to foreign folders: `menuTarget` has Main select
        // the hit's folder first, so the folder-scoped actions hit the right
        // message (the results stay on screen).
        AppMenuItem {
            visible: root.searching || root.combined
            glyph: Icons.mail
            label: qsTr("Open message")
            onTriggered: {
                if (root.combined)
                    root.emitLater(root.combinedMessageSelected, root.menuCombined);
                else
                    Qt.callLater(root.searchJump, root.menuFolderPath, root.menuUid);
            }
        }
        MenuSeparator {
            visible: root.searching || root.combined
        }
        AppMenuItem {
            glyph: root.menuUnread ? Icons.markRead : Icons.markUnread
            label: root.menuUnread ? qsTr("Mark as read") : qsTr("Mark as unread")
            onTriggered: {
                if (root.combined)
                    root.combinedMenuAction(root.menuUnread ? "mark_read" : "mark_unread");
                else
                    Qt.callLater(root.markReadRequested, root.menuTarget(), root.menuUnread);
            }
        }
        AppMenuItem {
            glyph: root.menuStarred ? Icons.starBorder : Icons.star
            label: root.menuStarred ? qsTr("Remove star") : qsTr("Star")
            onTriggered: {
                if (root.combined)
                    root.combinedMenuAction(root.menuStarred ? "unstar" : "star");
                else
                    root.emitLater(root.starToggled, root.menuTarget());
            }
        }
        AppMenuItem {
            glyph: Icons.archive
            label: qsTr("Archive")
            onTriggered: root.combined ? root.combinedMenuAction("archive") : root.emitLater(root.archiveRequested,
                                                                                             root.menuTarget())
        }
        AppMenuItem {
            glyph: Icons.driveFileMove
            label: qsTr("Move to…")
            onTriggered: root.combined ? root.combinedMenuAction("move") : root.emitLater(root.moveRequested, root.menuTarget(
                                                                                              ))
        }
        AppMenuItem {
            glyph: root.menuDeletePermanent ? Icons.deleteForever : Icons.trash
            label: root.menuDeletePermanent ? qsTr("Delete permanently…") : qsTr("Move to Trash")
            onTriggered: root.combined ? root.combinedMenuAction("delete") : root.emitLater(root.deleteRequested, root.menuTarget(
                                                                                                ))
        }
        MenuSeparator {}
        AppMenuItem {
            glyph: Icons.search
            label: qsTr("Find similar")
            onTriggered: root.combined ? root.combinedMenuAction("similar") : root.emitLater2(root.findSimilarRequested,
                                                                                              root.menuFolderPath,
                                                                                              root.menuUid)
        }
        AppMenu {
            title: qsTr("Save as .eml")
            icon.name: Icons.fileDownload

            AppMenuItem {
                glyph: Icons.attachFile
                label: qsTr("Everything (all attachments)…")
                onTriggered: exportEmlDialog.openFor(root.menuFolderPath, root.menuUid, root.combined
                                                     ? root.menuCombined.account_id : root.accountId, "all")
            }
            AppMenuItem {
                glyph: Icons.image
                label: qsTr("Inline images only…")
                onTriggered: exportEmlDialog.openFor(root.menuFolderPath, root.menuUid, root.combined
                                                     ? root.menuCombined.account_id : root.accountId, "inline_only")
            }
            AppMenuItem {
                glyph: Icons.block
                label: qsTr("Without any attachments…")
                onTriggered: exportEmlDialog.openFor(root.menuFolderPath, root.menuUid, root.combined
                                                     ? root.menuCombined.account_id : root.accountId, "none")
            }
        }
        AppMenuItem {
            visible: !root.menuDeletePermanent
            glyph: Icons.deleteForever
            label: qsTr("Delete permanently…")
            onTriggered: root.combined ? root.combinedMenuAction("purge") : root.emitLater(root.purgeRequested, root.menuTarget(
                                                                                               ))
        }
    }

    AppMenu {
        id: selectMenu

        AppMenuItem {
            glyph: Icons.selectAll
            label: qsTr("Select all visible")
            onTriggered: root.selectAll()
        }
        AppMenuItem {
            glyph: Icons.deselect
            label: qsTr("Select none")
            onTriggered: root.selectNone()
        }
        AppMenuItem {
            glyph: Icons.markUnread
            label: qsTr("Select unread")
            onTriggered: root.selectUnread()
        }
        AppMenuItem {
            glyph: Icons.star
            label: qsTr("Select starred")
            onTriggered: root.selectStarred()
        }
        AppMenuItem {
            glyph: Icons.swapHoriz
            label: qsTr("Invert selection")
            onTriggered: root.invertSelection()
        }
    }

    AppMenu {
        id: sortMenu

        // No glyphs here on purpose: the tick column already marks the
        // active sort, and an icon per row would fight it.
        AppMenuItem {
            label: root.sortTick("date", true) + qsTr("Date: newest first")
            onTriggered: root.sortRequested("date", true)
        }
        AppMenuItem {
            label: root.sortTick("date", false) + qsTr("Date: oldest first")
            onTriggered: root.sortRequested("date", false)
        }
        MenuSeparator {}
        AppMenuItem {
            label: root.sortTick("from", false) + qsTr("From: A to Z")
            onTriggered: root.sortRequested("from", false)
        }
        AppMenuItem {
            label: root.sortTick("from", true) + qsTr("From: Z to A")
            onTriggered: root.sortRequested("from", true)
        }
        MenuSeparator {}
        AppMenuItem {
            label: root.sortTick("subject", false) + qsTr("Subject: A to Z")
            onTriggered: root.sortRequested("subject", false)
        }
        AppMenuItem {
            label: root.sortTick("subject", true) + qsTr("Subject: Z to A")
            onTriggered: root.sortRequested("subject", true)
        }
    }

    AppMenu {
        id: filterMenu

        // Each entry toggles one quick filter; several can stay on at once
        // (AND-combined). The tick column marks what is active.
        AppMenuItem {
            glyph: Icons.markUnread
            label: root.filterTick(root.filterUnread) + qsTr("Unread only")
            onTriggered: root.filterUnread = !root.filterUnread
        }
        AppMenuItem {
            glyph: Icons.star
            label: root.filterTick(root.filterStarred) + qsTr("Starred only")
            onTriggered: root.filterStarred = !root.filterStarred
        }
        AppMenuItem {
            glyph: Icons.attachFile
            label: root.filterTick(root.filterAttachments) + qsTr("With attachments")
            onTriggered: root.filterAttachments = !root.filterAttachments
        }
        MenuSeparator {}
        AppMenuItem {
            glyph: Icons.schedule
            label: qsTr("Today")
            onTriggered: root.applyDatePreset("today")
        }
        AppMenuItem {
            glyph: Icons.schedule
            label: qsTr("Last 7 days")
            onTriggered: root.applyDatePreset("week")
        }
        AppMenuItem {
            glyph: Icons.schedule
            label: qsTr("Last 30 days")
            onTriggered: root.applyDatePreset("month")
        }
        AppMenuItem {
            glyph: Icons.schedule
            label: qsTr("Older than 30 days")
            onTriggered: root.applyDatePreset("older_month")
        }
        AppMenuItem {
            glyph: Icons.event
            label: root.hasDateFilter ? qsTr("Custom range… (%1)").arg(root.dateLabel()) : qsTr("Custom range…")
            onTriggered: dateDialog.openFor(root.filterAfter, root.filterBefore)
        }
        MenuSeparator {
            visible: root.hasDateFilter
        }
        AppMenuItem {
            visible: root.hasDateFilter
            glyph: Icons.clear
            label: root.dateLabel() !== "" ? qsTr("Clear dates (%1)").arg(root.dateLabel()) : qsTr("Clear dates")
            onTriggered: {
                root.filterAfter = "";
                root.filterBefore = "";
            }
        }
        MenuSeparator {
            visible: root.hasQuickFilter
        }
        AppMenuItem {
            visible: root.hasQuickFilter
            glyph: Icons.clear
            label: qsTr("Clear filters")
            onTriggered: {
                root.filterUnread = false;
                root.filterStarred = false;
                root.filterAttachments = false;
                root.filterAfter = "";
                root.filterBefore = "";
            }
        }
    }

    // Custom date range: After (inclusive) and Before (exclusive) as
    // `YYYY-MM-DD`. Both set shows the days between; either alone is an
    // open-ended cutoff. Bounds are normalised by mailcore, so `2026-9-1`
    // reads like `2026-09-01` and nonsense stays empty.
    AppDialog {
        id: dateDialog
        title: qsTr("Filter by date")
        subtitle: qsTr("After is inclusive, Before is exclusive (YYYY-MM-DD)")
        preferredWidth: 440
        preferredHeight: 340
        minWidth: 360
        minHeight: 300

        property string errorText: ""

        function openFor(after, before) {
            afterField.text = after || "";
            beforeField.text = before || "";
            dateDialog.errorText = "";
            dateDialog.open();
        }

        footer: RowLayout {
            spacing: Theme.sm
            Item {
                Layout.fillWidth: true
            }
            AppButton {
                Layout.rightMargin: Theme.xs
                Layout.bottomMargin: Theme.md
                text: qsTr("Cancel")
                onClicked: dateDialog.close()
            }
            AppButton {
                Layout.rightMargin: Theme.lg + 8
                Layout.bottomMargin: Theme.md
                text: qsTr("Apply")
                intent: "primary"
                onClicked: {
                    if (!root.backend)
                        return;
                    // Read and checked by mailcore, the same rule as Android.
                    var r = JSON.parse(root.backend.date_range_check_json(afterField.text, beforeField.text));
                    if (r.error) {
                        dateDialog.errorText = r.error;
                        return;
                    }
                    root.filterAfter = r.after;
                    root.filterBefore = r.before;
                    dateDialog.close();
                }
            }
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: Theme.sm
            FormField {
                Layout.fillWidth: true
                label: qsTr("After (inclusive)")
            }
            AppTextField {
                id: afterField
                Layout.fillWidth: true
                placeholderText: qsTr("2026-09-01")
            }
            FormField {
                Layout.fillWidth: true
                label: qsTr("Before (exclusive)")
            }
            AppTextField {
                id: beforeField
                Layout.fillWidth: true
                placeholderText: qsTr("2026-10-01")
            }
            Label {
                Layout.fillWidth: true
                visible: dateDialog.errorText !== ""
                wrapMode: Text.Wrap
                color: Theme.danger
                font.pixelSize: Theme.fontSmall
                text: dateDialog.errorText
            }
            Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Theme.textMuted
                font.pixelSize: Theme.fontSmall
                text: qsTr("Set both for the days between, or one for an open-ended cutoff.")
            }
        }
    }

    AppMenu {
        id: bulkMenu

        // Complete action set: the bulk bar collapses buttons into here on
        // narrow panes, so every bar action must have a menu twin.
        AppMenuItem {
            glyph: Icons.archive
            label: qsTr("Archive selected")
            onTriggered: {
                var uids = root.selectionTargets();
                Qt.callLater(root.bulkArchiveRequested, uids);
            }
        }
        AppMenuItem {
            glyph: root.bulkDeletePermanent ? Icons.deleteForever : Icons.trash
            label: root.bulkDeletePermanent ? qsTr("Delete selected permanently…") : qsTr("Move selected to Trash")
            onTriggered: {
                var uids = root.selectionTargets();
                Qt.callLater(root.bulkDeleteRequested, uids);
            }
        }
        AppMenuItem {
            glyph: Icons.driveFileMove
            label: qsTr("Move selected to…")
            onTriggered: {
                var uids = root.selectionTargets();
                Qt.callLater(root.bulkMoveRequested, uids);
            }
        }
        AppMenuItem {
            glyph: Icons.markRead
            label: qsTr("Mark selected as read")
            onTriggered: root.emitLater2(root.bulkMarkReadRequested, root.selectionTargets(), true)
        }
        AppMenuItem {
            glyph: Icons.markUnread
            label: qsTr("Mark selected as unread")
            onTriggered: root.emitLater2(root.bulkMarkReadRequested, root.selectionTargets(), false)
        }
        AppMenuItem {
            glyph: root.selectionAllStarred() ? Icons.starBorder : Icons.star
            label: root.selectionAllStarred() ? qsTr("Remove star from selected") : qsTr("Star selected")
            onTriggered: root.emitLater2(root.bulkStarRequested, root.selectionTargets(), !root.selectionAllStarred())
        }
        MenuSeparator {}
        AppMenuItem {
            glyph: Icons.markUnread
            label: qsTr("Select unread")
            onTriggered: root.selectUnread()
        }
        AppMenuItem {
            glyph: Icons.star
            label: qsTr("Select starred")
            onTriggered: root.selectStarred()
        }
        AppMenuItem {
            glyph: Icons.clear
            label: qsTr("Clear selection")
            onTriggered: root.clearSelection()
        }
        // Where deleting already destroys, the delete entry above says so
        // and this one would only repeat it.
        MenuSeparator {
            visible: !root.bulkDeletePermanent
        }
        AppMenuItem {
            visible: !root.bulkDeletePermanent
            glyph: Icons.deleteForever
            label: qsTr("Delete permanently…")
            onTriggered: {
                var uids = root.selectionTargets();
                Qt.callLater(root.bulkPurgeRequested, uids);
            }
        }
    }

    // Over the list's bottom-right corner (the list sits in the Column at
    // the root's origin, so its geometry is root-relative).
    ScrollJumpButtons {
        target: list
        x: list.x + list.width - width - Theme.md
        y: list.y + list.height - height - Theme.sm
    }

    // Empty states, distinguishing "nothing here" from "nothing matched".
    Column {
        anchors.centerIn: parent
        spacing: Theme.sm
        visible: filtered.count === 0
        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.hasAnyFilter ? Icons.search : Icons.inbox
            font.family: Icons.fontFamily
            font.pixelSize: 32
            opacity: 0.5
        }
        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            color: Theme.textMuted
            font.pixelSize: Theme.fontBase
            text: root.emptyText()
        }
        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            color: Theme.textMuted
            font.pixelSize: Theme.fontSmall
            visible: !root.hasAnyFilter
            text: qsTr("Press ⟳ to sync")
        }
    }

    EmlExportDialog {
        id: exportEmlDialog
        backend: root.backend
        accountId: root.accountId
        onStatusMessage: text => root.statusMessage(text)
        onExportFailed: message => root.errorMessage(qsTr("Could not save .eml"), message)
    }
}
