import QtQuick
import com.remarkable
import xofm.bindings.qt
import xofm.libs.devicescreen
import xofm.libs.library

// Notebooks of the tablet itself, made the way reMarkable's own "Create notebook" window makes them (OS 3.29).
// This is the only file that needs reMarkable's modules: if an OS update changes them, the rest of the app works.
Item {
    function create(name, folderId) {
        if (!SystemMonitor.enoughFreeSpaceForCreating) throw new Error("Not enough free space on this tablet.");
        const notebook = Library.entryForId(LibraryController.createDocument(folderId, name));
        LibraryController.setOrientation(notebook.id, Qt.Vertical);
        DocumentController.setTemplateForPage(notebook.id, notebook.lastOpenedPage, "Blank", DeviceScreenInfo.paperSize);
        return notebook.id.toString();
    }
    function nameOf(id) { // "" when it is not on the tablet any more
        const entry = Library.entryForId(id);
        return entry && String(entry.parentId) !== "trash" ? entry.visibleName : "";
    }
}
