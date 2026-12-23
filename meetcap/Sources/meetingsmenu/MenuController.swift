import AppKit
import ServiceManagement
import UniformTypeIdentifiers

/// The menu bar item: starting and ending a meeting, and the active and recent meetings, each opening its window.
@MainActor
final class MenuController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let itemName = "meetings"
    private var statusItem: NSStatusItem?
    /// The time the icon shows, nil while nothing is recorded.
    private var shownTime: String?
    private let windows = MeetingWindows()
    private let calls = CallRecorder()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.shortcuts()
        // On a full menu bar macOS puts a new item behind the notch, where nobody finds it. This key is where AppKit keeps
        // the place of an item, as the distance from the right edge; set once, so moving it with Cmd-drag sticks.
        let place = "NSStatusItem Preferred Position \(Self.itemName)"
        if UserDefaults.standard.object(forKey: place) == nil { UserDefaults.standard.set(300, forKey: place) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = Self.itemName
        item.button?.image = RecordingIcon.idle
        item.button?.toolTip = "Otto"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        windows.onEnd = { [weak self] in self?.endMeeting() }
        calls.start()
        updateIcon()
        // Looking at the process also notices a recording that crashed. `.common` keeps the time right while the menu is open.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateIcon()
                self?.windows.closeDeleted()
                self?.windows.showNewRecording()
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateIcon() {
        let time = StartMeeting.recording().map { RecordingIcon.label(since: $0.start) }
        guard time != shownTime, let item = statusItem else { return }
        shownTime = time
        item.length = time == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
        item.button?.image = time.map(RecordingIcon.recording) ?? RecordingIcon.idle
        item.button?.toolTip = time.map { "Otto, recording for \($0)" } ?? "Otto"
    }

    /// A click on the Dock icon brings the meeting windows back. Without any, opening the app again shows the menu in the
    /// middle of the screen, for when the menu bar has no room for the item.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if windows.areOpen { return true }
        guard let menu = statusItem?.menu, let screen = NSScreen.main?.visibleFrame else { return false }
        NSApp.activate(ignoringOtherApps: true)
        // After this call returns: the menu blocks until it closes.
        DispatchQueue.main.async {
            menu.popUp(positioning: nil, at: NSPoint(x: screen.midX - 120, y: screen.maxY - 120), in: nil)
        }
        return false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let folders = StartMeeting.folders(), active = StartMeeting.recording().flatMap { Meeting(folder: $0.folder) }
        let recent = active != nil ? [] : RecentFolders.list(saved: (folders ?? []).map(\.path))
        fill(menu, with: Meeting.recent(limit: 10, active: active), folders: folders, recent: recent, active: active)
    }

    func fill(_ menu: NSMenu, with meetings: [Meeting], folders: [SavedFolder]?, recent: [URL], active: Meeting?) {
        menu.removeAllItems()
        if let active {
            let item = add(menu, "Active Meeting", #selector(openMeeting))
            item.subtitle = Self.shortened(active.title)
            item.representedObject = active
            add(menu, "End Meeting…", #selector(endMeeting))
        } else {
            menu.addItem(withTitle: "Start Meeting", action: nil, keyEquivalent: "").submenu = startMenu(folders?.map(\.name), recent)
        }
        let automatic = add(menu, "Record Calls Automatically", #selector(toggleCalls))
        automatic.state = calls.isOn ? .on : .off
        automatic.subtitle = calls.note.map(Self.shortened)
        automatic.toolTip = calls.note
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: meetings.isEmpty ? "No meetings yet" : "Recent meetings"))
        for meeting in meetings {
            let item = add(menu, Self.shortened(meeting.title), #selector(openMeeting))
            item.subtitle = Self.when(meeting.start) + (meeting.hasSummary ? "" : ", no summary")
            item.toolTip = meeting.title
            item.representedObject = meeting
        }
        menu.addItem(.separator())
        add(menu, "Open Meetings Folder", #selector(openFolder))
        add(menu, "Open Config File", #selector(openConfig))
        menu.addItem(.separator())
        add(menu, "Start at Login", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        add(menu, "Quit", #selector(quit))
    }

    private func startMenu(_ folders: [String]?, _ recent: [URL]) -> NSMenu {
        let menu = NSMenu()
        add(menu, "No Folder", #selector(startWithoutFolder))
        menu.addItem(.separator())
        for folder in folders ?? [] {
            add(menu, folder, #selector(startInFolder)).representedObject = folder
        }
        if folders == nil { menu.addItem(withTitle: "The config file has an error", action: nil, keyEquivalent: "") }
        if folders != [] { menu.addItem(.separator()) }
        if !recent.isEmpty {
            menu.addItem(.sectionHeader(title: "Recent"))
            for (folder, label) in zip(recent, RecentFolders.labels(recent, saved: folders ?? [])) {
                let item = add(menu, label, #selector(startInFolder))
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
        return menu
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    static func shortened(_ title: String) -> String {
        title.count <= 50 ? title : title.prefix(49).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// "Today at 2:00 PM", "Yesterday at …", else the date.
    static func when(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }

    @objc private func startWithoutFolder() { start(in: nil) }

    @objc private func startInFolder(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? String else { return }
        start(in: folder)
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "Which folder is the meeting about?"
        panel.prompt = "Start Meeting"
        let keep = KeepFolderView()
        panel.accessoryView = keep
        panel.isAccessoryViewDisclosed = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        guard let name = keep.name(for: folder) else { return start(in: folder.path) }
        StartMeeting.run(["folder", "add", "--", name, folder.path]) { [weak self] problem in
            // The meeting starts either way; only keeping the folder failed.
            self?.start(in: problem == nil ? name : folder.path)
            if let problem { NSAlert.show("Could not keep the folder in the menu", problem) }
        }
    }

    /// `folder` is a path or the name of a saved folder.
    private func start(in folder: String?) {
        meet(["open"] + (folder.map { ["--folder=\($0)"] } ?? []), "Could not start the meeting")
    }

    @objc private func endMeeting() {
        guard let recording = StartMeeting.recording() else { return }
        let hasSession = { Meeting(folder: recording.folder)?.hasSession == true }
        let alert = NSAlert()
        alert.messageText = "End the meeting?"
        alert.informativeText = hasSession() ? "Recording stops, and the meeting's Claude session writes the summary."
            : "Recording stops. The meeting has no Claude session, so it gets a summary only if you ask for one in its window."
        alert.addButton(withTitle: "End Meeting")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        // The meeting may have ended, and another begun, while the question was open.
        guard alert.runModal() == .alertFirstButtonReturn, StartMeeting.recording() == recording else { return }
        // A session may have joined while the question was open.
        guard hasSession() else {
            StartMeeting.run(["stop", "--no-wait"], folder: recording.folder) { problem in
                if let problem { NSAlert.show("Could not end the meeting", problem) }
            }
            return
        }
        // This waits for the summary, so it also fails when that takes minutes or no Claude session is left to write one.
        let id = recording.folder.lastPathComponent
        windows.setWriting(id, true)
        StartMeeting.run(["stop"], folder: recording.folder) { [weak self] problem in
            self?.windows.setWriting(id, false)
            guard let problem else { return }
            NSAlert.show(StartMeeting.recording() == recording ? "Could not end the meeting" : "The meeting ended, but there is no summary yet", problem)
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
        meet(["folder", "remove", "--", folder], "Could not remove the folder")
    }

    /// In the text editor: the default app for .json files may be a whole IDE.
    @objc private func openConfig() {
        let file = StartMeeting.configFile
        do {
            if !FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "{\n}\n".write(to: file, atomically: true, encoding: .utf8)
            }
        } catch {
            NSAlert.show("Could not create the config file", error.localizedDescription)
            return
        }
        guard let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    private func meet(_ arguments: [String], _ failure: String) {
        StartMeeting.run(arguments) { problem in
            if let problem { NSAlert.show(failure, problem) }
        }
    }

    @objc private func openMeeting(_ sender: NSMenuItem) {
        guard let meeting = sender.representedObject as? Meeting else { return }
        windows.show(meeting)
    }

    @objc private func openFolder() {
        if !NSWorkspace.shared.open(Meeting.root) {
            NSAlert.show("There is no meetings folder yet", "\(Meeting.root.path) is created by the first meeting.")
        }
    }

    @objc private func toggleCalls() { calls.toggle() }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert.show("Could not change the login item", error.localizedDescription)
            return
        }
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

private extension MenuController {
    /// The menu bar while a meeting window is open. Quit has no Cmd-Q, because it also removes the menu bar item.
    static func shortcuts() -> NSMenu {
        let app = NSMenu(title: "Otto")
        app.addItem(withTitle: "Hide Otto", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Otto", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let main = NSMenu()
        for submenu in [app, edit, window] {
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            main.addItem(item)
        }
        return main
    }
}
