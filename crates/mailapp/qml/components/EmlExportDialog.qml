import QtQuick
import QtQuick.Dialogs
import QtCore

// "Save as .eml" for one message, shared by the list's row menu and the
// reader. Naming, attachment download and writing are mailcore's
// (`suggested_eml_name`, `export_message`); this only asks where.
FileDialog {
    id: root

    property var backend
    property int accountId: -1
    property int targetAccountId: -1
    property string folderPath: ""
    property int uid: -1
    property string exportMode: "all"

    signal statusMessage(string text)
    signal exportFailed(string message)

    title: root.exportMode === "none" ? qsTr("Save as .eml (without attachments)") : root.exportMode === "inline_only" ? qsTr(
                                                                                                                             "Save as .eml (inline images only)") :
                                                                                                                         qsTr("Save as .eml")
    fileMode: FileDialog.SaveFile
    nameFilters: [qsTr("Mail files (*.eml)"), qsTr("All files (*)")]

    // `folderPath` names the message's folder in `accountId`.
    function openFor(folderPath, uid, account, mode) {
        if (!root.backend || uid < 0)
            return;
        root.folderPath = folderPath;
        root.uid = uid;
        root.targetAccountId = account === undefined ? root.accountId : account;
        root.exportMode = mode === undefined ? "all" : mode;
        var dir = StandardPaths.writableLocation(StandardPaths.DownloadLocation).toString().replace(/\\/g, "/");
        if (dir.indexOf("file:") !== 0)
            dir = "file://" + (dir.length >= 2 && dir[1] === ":" ? "/" : "") + dir;
        var name = root.backend.suggested_eml_name(root.targetAccountId, folderPath, uid);
        root.selectedFile = dir.replace(/\/+$/, "") + "/" + encodeURIComponent(name);
        root.open();
    }

    onAccepted: {
        root.statusMessage(qsTr("Exporting…"));
        var r = root.backend.export_message(root.targetAccountId, root.folderPath, root.uid, root.selectedFile.toString(
                                                ), root.exportMode);
        if (r !== "")
            root.exportFailed(r);
    }
}
