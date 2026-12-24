// ABOUTME: The open meeting windows: opens them for the menu and for a recording that just began, and runs `otto` for
// ABOUTME: their buttons. Remembers which summaries are being written, also while a window is closed.

import AppKit

@MainActor
final class MeetingWindows: NSObject {
    /// Asks whether to end the meeting being recorded.
    var onEnd: (() -> Void)?
    /// By the meeting's `id`, as is `writing`.
    private var windows: [String: MeetingWindow] = [:] {
        didSet {
            // Only an app in the Dock is in Cmd-Tab, where a window behind others is found again.
            if windows.isEmpty != oldValue.isEmpty { NSApp.setActivationPolicy(windows.isEmpty ? .accessory : .regular) }
        }
    }
    var areOpen: Bool { !windows.isEmpty }
    /// The meetings whose summary `otto` was asked for and hasn't finished.
    private var writing: Set<String> = []
    /// The last recording whose window was opened, or would have been.
    private var announced: URL?

    /// Opens the window of a recording that just began, behind nothing but without taking the keyboard from the call.
    func showNewRecording() {
        guard let recording = StartMeeting.recording(), recording.folder != announced else { return }
        announced = recording.folder
        guard StartMeeting.showsWindow(), let meeting = Meeting(folder: recording.folder) else { return }
        show(meeting, focus: false)
    }

    /// For a meeting deleted here, in Finder, or by `otto` because nothing was said in it.
    func closeDeleted() {
        for window in windows.values where !FileManager.default.fileExists(atPath: window.meeting.folder.path) {
            window.close()
        }
    }

    /// Has a new Claude run write the summary of a meeting that ended without one.
    private func summarize(_ meeting: Meeting) {
        guard !writing.contains(meeting.id) else { return }
        setWriting(meeting.id, true)
        StartMeeting.run(["finish"], folder: meeting.folder) { [weak self] problem in
            self?.setWriting(meeting.id, false)
            if let problem { NSAlert.show("Could not write the summary", problem) }
        }
    }

    func setWriting(_ id: String, _ on: Bool) {
        if on { writing.insert(id) } else { writing.remove(id) }
        windows[id]?.isWriting = on
    }

    private func delete(_ meeting: Meeting) {
        do {
            try meeting.delete()
        } catch {
            NSAlert.show("Could not delete the meeting", error.localizedDescription)
        }
        closeDeleted()
    }

    private func rename(_ speaker: String, to name: String, in meeting: Meeting) {
        StartMeeting.run(["name", "--", speaker, name], folder: meeting.folder) { [weak self] problem in
            self?.windows[meeting.id]?.refresh()
            if let problem { NSAlert.show("Could not name the speaker", problem) }
        }
    }

    /// In the user's terminal. `otto` tells whether the meeting is still recording, which may have changed since the click.
    private func startSession(about meeting: Meeting, in folder: String?) {
        StartMeeting.run(["open", "--session"] + (folder.map { ["--folder=\($0)"] } ?? []), folder: meeting.folder) { problem in
            if let problem { NSAlert.show("Could not start the Claude session", problem) }
        }
    }

    func show(_ meeting: Meeting, focus: Bool = true) {
        let window: MeetingWindow
        if let open = windows[meeting.id] {
            window = open
            window.refresh()
        } else {
            window = MeetingWindow(meeting: meeting)
            window.isWriting = writing.contains(meeting.id)
            window.onEnd = { [weak self] in self?.onEnd?() }
            window.onSummarize = { [weak self] in self?.summarize(meeting) }
            window.onDelete = { [weak self] in self?.delete(meeting) }
            window.onRename = { [weak self] in self?.rename($0, to: $1, in: meeting) }
            window.onSession = { [weak self] in self?.startSession(about: meeting, in: $0) }
            windows[meeting.id] = window
            NotificationCenter.default.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window.window)
        }
        guard focus else {
            window.window?.orderFrontRegardless()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        window.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func closed(_ notification: Notification) {
        windows = windows.filter { $0.value.window !== notification.object as? NSWindow }
    }
}

extension NSAlert {
    static func show(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
