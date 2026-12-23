// ABOUTME: The menu that picks a folder: none, a saved one, a recent one or any other. Start Meeting uses it, and so does
// ABOUTME: the button of the meeting window that starts a Claude session.

import AppKit

@MainActor
final class FolderMenu: NSObject, NSMenuDelegate {
    /// What the folder is for, in the panel for any other folder.
    private let question: String
    /// The panel's button.
    private let verb: String
    /// Gets a path, the name of a saved folder, or nil for no folder.
    private let pick: (String?) -> Void

    init(question: String, verb: String, pick: @escaping (String?) -> Void) {
        (self.question, self.verb, self.pick) = (question, verb, pick)
    }

    /// For a menu that has this as its delegate.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let folders = StartMeeting.folders()
        fill(menu, folders: folders?.map(\.name), recent: RecentFolders.list(saved: (folders ?? []).map(\.path)))
    }

    /// `folders` is nil if the config file can't be read.
    func fill(_ menu: NSMenu, folders: [String]?, recent: [URL]) {
        menu.removeAllItems()
        add(menu, "No Folder", #selector(pickNone))
        menu.addItem(.separator())
        for folder in folders ?? [] {
            add(menu, folder, #selector(pickFolder)).representedObject = folder
        }
        if folders == nil { menu.addItem(withTitle: "The config file has an error", action: nil, keyEquivalent: "") }
        if folders != [] { menu.addItem(.separator()) }
        if !recent.isEmpty {
            menu.addItem(.sectionHeader(title: "Recent"))
            for (folder, label) in zip(recent, RecentFolders.labels(recent, saved: folders ?? [])) {
                let item = add(menu, label, #selector(pickFolder))
                item.toolTip = folder.path
                item.representedObject = folder.path
            }
            menu.addItem(.separator())
        }
        add(menu, "Choose Folder…", #selector(chooseFolder))
        if let folders, !folders.isEmpty {
            let remove = NSMenu()
            for folder in folders {
                add(remove, folder + "…", #selector(removeFolder)).representedObject = folder
            }
            menu.addItem(withTitle: "Remove Folder", action: nil, keyEquivalent: "").submenu = remove
        }
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func pickNone() { pick(nil) }

    @objc private func pickFolder(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? String else { return }
        pick(folder)
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = question
        panel.prompt = verb
        let keep = KeepFolderView()
        panel.accessoryView = keep
        panel.isAccessoryViewDisclosed = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        guard let name = keep.name(for: folder) else { return pick(folder.path) }
        StartMeeting.run(["folder", "add", "--", name, folder.path]) { [pick] problem in
            // The folder is used either way; only keeping it failed.
            pick(problem == nil ? name : folder.path)
            if let problem { NSAlert.show("Could not keep the folder in the menu", problem) }
        }
    }

    @objc private func removeFolder(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? String else { return }
        let alert = NSAlert()
        alert.messageText = "Remove “\(folder)” from the menu?"
        alert.informativeText = "The folder itself and its meetings stay."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        StartMeeting.run(["folder", "remove", "--", folder]) { problem in
            if let problem { NSAlert.show("Could not remove the folder", problem) }
        }
    }
}
