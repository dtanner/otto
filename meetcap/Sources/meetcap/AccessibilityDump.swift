import AppKit
import ApplicationServices
import Calls
import Foundation

/// Writes the tree of every window of `bundleID` to `<dir>/tree.txt`, then for `watch` seconds logs the lines that
/// appear and disappear to `<dir>/changes.txt`. The files can hold message text, so only counts go to stdout and the
/// files are readable by the owner only.
func dumpAccessibility(bundleID: String, windowFilter: String?, dir: URL, watch: TimeInterval) throws {
    let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    guard AXIsProcessTrustedWithOptions(prompt) else {
        throw MeetcapError("no Accessibility permission: allow Otto (or your terminal app) in System Settings > "
            + "Privacy & Security > Accessibility, then run again")
    }
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
        throw MeetcapError("\(bundleID) is not running")
    }
    let reader = AXReader(pid: app.processIdentifier)
    let wasOn = reader.setManualAccessibility(true)
    // The full tree costs the app CPU, so leave it as it was found.
    defer { if !wasOn { _ = reader.setManualAccessibility(false) } }
    Thread.sleep(forTimeInterval: 2)  // Chromium builds the tree asynchronously

    func snapshot() -> [String] {
        reader.windows().flatMap { window -> [String] in
            let title = reader.title(window)
            if let windowFilter, !title.localizedCaseInsensitiveContains(windowFilter) { return [] }
            return ["=== window \"\(title)\""] + reader.nodes(window).map(\.line)
        }
    }
    func create(_ name: String, _ text: String) throws -> FileHandle {
        let url = dir.appendingPathComponent(name)
        guard FileManager.default.createFile(
            atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
        else { throw MeetcapError("cannot write \(url.path)") }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        return handle
    }

    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let start = Date()
    var last = snapshot()
    let elapsed = Date().timeIntervalSince(start)
    try create("tree.txt", last.joined(separator: "\n") + "\n").close()
    print(String(
        format: "%d windows, %d elements, read in %.2fs → %@", reader.windows().count, last.count, elapsed,
        dir.appendingPathComponent("tree.txt").path))
    guard watch > 0 else { return }

    let changes = try create("changes.txt", "")
    defer { try? changes.close() }
    let clock = DateFormatter()
    clock.dateFormat = "HH:mm:ss.SSS"
    var polls = 0
    var changed = 0
    let end = Date().addingTimeInterval(watch)
    print("watching for \(Int(watch)) s")
    while Date() < end {
        Thread.sleep(forTimeInterval: 0.1)
        let time = clock.string(from: Date())
        let next = snapshot()
        polls += 1
        let diff = next.difference(from: last)
        guard !diff.isEmpty else { continue }
        changed += 1
        var text = ""
        for change in diff {
            switch change {
            case let .remove(_, line, _): text += "\(time) - \(line)\n"
            case let .insert(_, line, _): text += "\(time) + \(line)\n"
            }
        }
        try changes.write(contentsOf: Data(text.utf8))
        last = next
    }
    print("\(polls) polls, \(changed) with changes → \(dir.appendingPathComponent("changes.txt").path)")
}
