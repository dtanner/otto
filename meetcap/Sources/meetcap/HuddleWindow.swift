// ABOUTME: Finds the call window of Slack or Teams and reads who is in the call and who is speaking.
// ABOUTME: Used to name speakers and to tell the others in a call that it is transcribed.

import AppKit
import ApplicationServices
import Calls
import Foundation

let slackBundleID = "com.tinyspeck.slackmacgap"
let teamsBundleID = "com.microsoft.teams2"

/// One participant tile in the call window of Slack or Teams.
struct HuddleTile: Equatable {
    let name: String
    let isSelf: Bool
    let speaking: Bool
}

/// Subtrees of the huddle window without tiles: the thread panel (it grows with messages), and table columns,
/// which repeat every cell already listed under its row.
func isOutsideHuddleGrid(_ node: AXNode) -> Bool {
    node.role == kAXColumnRole || node.hasClass("p-view_contents--secondary")
}

/// Participant tiles in a depth-first list of a window's elements (Slack 4.53).
///
/// A tile is a cell of class `p-huddle_peer_tile`, titled "View <name>'s profile". While the person speaks, overlays
/// inside it have the class `p-huddle_peer_tile__overlay--active_speaker`. The user's own tile has `gridcell-self_`
/// in its DOM id.
func huddleTiles(in nodes: [AXNode]) -> [HuddleTile] {
    var tiles: [HuddleTile] = []
    var seen: Set<String> = []
    for (index, node) in nodes.enumerated() where node.hasClass("p-huddle_peer_tile") {
        guard let name = profileName(node.title), seen.insert(node.domID.isEmpty ? name : node.domID).inserted else { continue }
        let inside = nodes[(index + 1)...].prefix { $0.depth > node.depth }
        tiles.append(HuddleTile(
            name: name, isSelf: node.domID.contains("gridcell-self_"),
            speaking: inside.contains { $0.hasClass("p-huddle_peer_tile__overlay--active_speaker") }))
    }
    return tiles
}

/// "View Priya Shah's profile" → "Priya Shah"; nil when the title has another form.
func profileName(_ title: String) -> String? {
    guard title.hasPrefix("View ") else { return nil }
    for suffix in ["'s profile", "’s profile", "' profile", "’ profile"] where title.hasSuffix(suffix) {
        let name = title.dropFirst("View ".count).dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
    return nil
}

/// Participant tiles in a depth-first list of a Teams meeting window's elements (Teams 26304, English).
///
/// Another person's tile is a menu item titled "Priya Shah, video is on, muted, Context menu is available", with the
/// name alone in a text below it. An unmuted tile has an outline element, which gets the class `vdi-frame-occlusion`
/// while the person speaks; the other class names are generated. The user's own tile is an image titled
/// "Myself video, Dan Tanner, Unmuted, …" and has no such outline.
func teamsTiles(in nodes: [AXNode]) -> [HuddleTile] {
    var tiles: [HuddleTile] = []
    for (index, node) in nodes.enumerated() {
        let name: String
        var speaking = false
        let isSelf = node.title.hasPrefix("Myself ") && node.title.hasSuffix(", Has context menu")
        if isSelf {
            name = teamsName(node.title.drop { $0 != "," }.dropFirst(2).description, label: nil)
        } else if node.role == kAXMenuItemRole, node.title.hasSuffix(", Context menu is available") {
            let inside = nodes[(index + 1)...].prefix { $0.depth > node.depth }
            // "Shah, Priya" has a comma of its own, so the label is safer than splitting the title.
            let label = inside.compactMap { $0.attributes[kAXValueAttribute] }.filter { node.title.hasPrefix($0 + ",") }
                .max { $0.count < $1.count }
            name = teamsName(node.title, label: label)
            speaking = inside.contains { $0.hasClass("vdi-frame-occlusion") }
        } else {
            continue
        }
        guard !name.isEmpty else { continue }
        // Someone can be shown twice, for example pinned and in the gallery.
        if let known = tiles.firstIndex(where: { $0.name == name && $0.isSelf == isSelf }) {
            speaking = speaking || tiles[known].speaking
            tiles[known] = HuddleTile(name: name, isSelf: isSelf, speaking: speaking)
        } else {
            tiles.append(HuddleTile(name: name, isSelf: isSelf, speaking: speaking))
        }
    }
    return tiles
}

/// The name from a tile's label, or from its title without the states after the name. "(Guest)" and the like are dropped.
private func teamsName(_ title: String, label: String?) -> String {
    let states: Set = [
        "context menu is available", "has context menu", "fill frame", "fit to frame", "muted", "unmuted", "video is on",
        "video is off", "video reconnecting",
    ]
    var name = label ?? title
    if label == nil {
        var parts = title.components(separatedBy: ", ")
        while let last = parts.last, states.contains(last.lowercased()) { parts.removeLast() }
        name = parts.joined(separator: ", ")
    }
    for suffix in [" (Guest)", " (External)", " (Unverified)"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
    return name.trimmingCharacters(in: .whitespaces)
}

/// Finds the call window of Slack or Teams and reads its tiles. Not thread-safe; use from one queue.
final class HuddleWindow {
    private struct CallApp {
        let name: String
        let bundleID: String
        let prune: (AXNode) -> Bool
        let tiles: ([AXNode]) -> [HuddleTile]
    }

    private let apps = [
        CallApp(name: "Slack huddle", bundleID: slackBundleID, prune: isOutsideHuddleGrid, tiles: huddleTiles),
        CallApp(name: "Teams meeting", bundleID: teamsBundleID, prune: { $0.role == kAXColumnRole }, tiles: teamsTiles),
    ]

    /// Running apps by bundle ID, with whether their web accessibility tree was off before.
    private var readers: [String: (pid: pid_t, reader: AXReader, restoreManual: Bool)] = [:]
    private var current: (app: CallApp, window: AXUIElement)?
    private var lastSeen = Date.distantPast
    private var nextSearch = Date.distantPast

    /// What the window belongs to, for messages.
    var source: String? { current?.app.name }
    var bundleID: String? { current?.app.bundleID }
    /// The call window with the reader of its app.
    var open: (window: AXUIElement, reader: AXReader)? {
        current.flatMap { app, window in reader(for: app).map { (window, $0) } }
    }

    /// The tiles now showing, none while the window redraws; nil when there is no call window.
    func tiles() -> [HuddleTile]? {
        if let (app, window) = current {
            if let reader = reader(for: app) {
                let tiles = app.tiles(reader.nodes(window, prune: app.prune))
                if !tiles.isEmpty {
                    lastSeen = Date()
                    return tiles
                }
                // Teams empties its tree for a moment when it redraws, so the window is kept for a few polls.
                if Date().timeIntervalSince(lastSeen) < 3 { return [] }
            }
            current = nil
        }
        // Searching reads every window in full, so without a call it runs only every 2 s.
        guard Date() >= nextSearch else { return nil }
        nextSearch = Date().addingTimeInterval(2)
        for app in apps {
            guard let reader = reader(for: app) else { continue }
            for candidate in reader.windows() {
                let tiles = app.tiles(reader.nodes(candidate, prune: app.prune))
                if !tiles.isEmpty {
                    current = (app, candidate)
                    lastSeen = Date()
                    return tiles
                }
            }
        }
        return nil
    }

    private func reader(for app: CallApp) -> AXReader? {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first else {
            readers[app.bundleID] = nil
            return nil
        }
        if let known = readers[app.bundleID], known.pid == running.processIdentifier { return known.reader }
        let reader = AXReader(pid: running.processIdentifier)
        let wasOn = reader.setManualAccessibility(true)
        readers[app.bundleID] = (running.processIdentifier, reader, !wasOn)
        return reader
    }

    /// Turns the web accessibility trees on again, in case another reader ended and turned them off.
    func wake() {
        for (id, entry) in readers where !entry.reader.setManualAccessibility(true) { readers[id]?.restoreManual = true }
    }

    /// Turns the web accessibility trees off again if they were off before.
    func close() {
        for entry in readers.values where entry.restoreManual { _ = entry.reader.setManualAccessibility(false) }
        (readers, current) = ([:], nil)
    }
}
