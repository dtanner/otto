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

    /// Turns the web accessibility trees off again if they were off before.
    func close() {
        for entry in readers.values where entry.restoreManual { _ = entry.reader.setManualAccessibility(false) }
        (readers, current) = ([:], nil)
    }
}

/// Polls the call window five times a second and passes who is highlighted to the namer.
final class HuddleReader: @unchecked Sendable {
    private let namer: SpeakerNamer
    private let queue = DispatchQueue(label: "meetcap.huddle")
    private var timer: DispatchSourceTimer?
    private let feed: AsyncStream<(Date, [HuddleTile])>.Continuation

    // Accessed only on `queue`.
    private let huddle = HuddleWindow()
    private var trusted = false
    private var nextTrustCheck = Date.distantPast
    private var found = false

    init(namer: SpeakerNamer) {
        self.namer = namer
        let (stream, continuation) = AsyncStream.makeStream(of: (Date, [HuddleTile]).self, bufferingPolicy: .unbounded)
        feed = continuation
        Task { for await (time, tiles) in stream { await namer.sample(at: time, tiles: tiles) } }
    }

    func start() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            report("[names: no Accessibility permission, so no automatic speaker names; allow Otto in System Settings > "
                + "Privacy & Security > Accessibility]")
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            huddle.close()
            feed.finish()
        }
    }

    private func poll() {
        if !trusted {
            // Picks up a permission granted while running.
            guard Date() >= nextTrustCheck else { return }
            nextTrustCheck = Date().addingTimeInterval(5)
            trusted = AXIsProcessTrusted()
            guard trusted else { return }
        }
        let time = Date()
        let tiles = huddle.tiles()
        if (tiles != nil) != found {
            found = tiles != nil
            report(found ? "[names: reading the \(huddle.source ?? "call") window]" : "[names: no call window; waiting]")
        }
        if let tiles { feed.yield((time, tiles)) }
    }
}

/// Matches `Speaker N` labels with the names the call app highlights, and records them in speakers.json.
///
/// Each speaker segment gives one vote to the name highlighted during most of it. A speaker is named once a name has
/// at least `minVotes` and `minShare` of that speaker's votes, so one mistimed highlight or misattributed line does not
/// name anyone.
actor SpeakerNamer {
    static let minSegment: TimeInterval = 1
    static let minCoverage = 0.5
    static let minVotes = 3
    static let minShare = 2.0 / 3

    private struct Sample {
        let time: Date
        let names: Set<String>
    }

    private let file: SpeakersFile
    private var samples: [Sample] = []
    private var votes: [String: [String: Int]] = [:]
    private var participants: Set<String> = []
    private var unsaved = false

    init(file: SpeakersFile) {
        self.file = file
    }

    func sample(at time: Date, tiles: [HuddleTile]) {
        // The user's voice is not on the call stream, so their own highlight says nothing about a call speaker.
        let others = tiles.filter { !$0.isSelf }
        samples.append(Sample(time: time, names: Set(others.filter(\.speaking).map(\.name))))
        // Utterances are capped at 35 s; two minutes also covers slow transcription.
        if let first = samples.first, first.time < time.addingTimeInterval(-150) {
            samples.removeAll { $0.time < time.addingTimeInterval(-120) }
        }
        // Keeps people who left: their lines are still in the transcript.
        let all = participants.union(others.map(\.name))
        if all != participants {
            participants = all
            save()
        }
    }

    func segment(speaker: String, start: Date, end: Date) {
        guard end.timeIntervalSince(start) >= Self.minSegment, let name = highlighted(from: start, to: end) else { return }
        votes[speaker, default: [:]][name, default: 0] += 1
        report("  (names: \(speaker) +1 \(name) → \(votes[speaker]!))")
        save()
    }

    /// The name highlighted in at least half the samples of a span, and at least twice as often as any other.
    private func highlighted(from start: Date, to end: Date) -> String? {
        let span = samples.filter { $0.time >= start && $0.time <= end }
        guard span.count >= 3 else { return nil }
        var counts: [String: Int] = [:]
        for sample in span { for name in sample.names { counts[name, default: 0] += 1 } }
        let ranked = counts.sorted { $0.value > $1.value }
        guard let best = ranked.first, Double(best.value) >= Self.minCoverage * Double(span.count),
            ranked.count < 2 || best.value >= 2 * ranked[1].value
        else { return nil }
        return best.key
    }

    private func winner(_ speaker: String) -> String? {
        guard let counts = votes[speaker], let best = counts.max(by: { $0.value < $1.value }) else { return nil }
        let total = counts.values.reduce(0, +)
        return best.value >= Self.minVotes && Double(best.value) >= Self.minShare * Double(total) ? best.key : nil
    }

    private func save() {
        var names: [String: String] = [:]
        for speaker in votes.keys { names[speaker] = winner(speaker) }
        do {
            for (speaker, name) in try file.update(participants: participants, names: names).sorted(by: { $0.key < $1.key }) {
                report("[names: \(speaker) is \(name)]")
            }
            unsaved = false
        } catch {
            // Someone may be halfway through writing the file; the next vote tries again.
            if !unsaved { report("[names: speakers.json not updated: \(error)]") }
            unsaved = true
        }
    }
}

/// speakers.json: `{"participants": [names], "speakers": {"Speaker 1": {"name": "...", "source": "auto"}}}`.
///
/// Claude writes to the same file with `"source": "manual"`. Only `auto` entries are ever replaced, and every other key
/// is kept.
struct SpeakersFile: Sendable {
    let url: URL

    /// Merges and writes if something changed. Returns the speakers whose name is new or different.
    @discardableResult
    func update(participants: Set<String>, names: [String: String]) throws -> [String: String] {
        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
                throw MeetcapError("speakers.json is not a JSON object")
            }
            root = object
        }
        if root["speakers"] != nil, !(root["speakers"] is [String: Any]) {
            throw MeetcapError("\"speakers\" in speakers.json is not an object")
        }
        var speakers = root["speakers"] as? [String: Any] ?? [:]
        var changed: [String: String] = [:]
        for (speaker, name) in names {
            if let entry = speakers[speaker] {
                guard let entry = entry as? [String: Any], entry["source"] as? String == "auto" else { continue }
                if entry["name"] as? String == name { continue }
            }
            speakers[speaker] = ["name": name, "source": "auto"]
            changed[speaker] = name
        }
        let known = Set(root["participants"] as? [String] ?? [])
        let all = known.union(participants)
        guard !changed.isEmpty || all != known else { return [:] }
        root["speakers"] = speakers
        root["participants"] = all.sorted()
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
        return changed
    }
}

/// `meetcap huddle`: prints the participants, then each change of who is highlighted.
func watchHuddle(seconds: TimeInterval) throws {
    guard AXIsProcessTrusted() else {
        throw MeetcapError("no Accessibility permission: allow your terminal app in System Settings > Privacy & Security > Accessibility")
    }
    let huddle = HuddleWindow()
    defer { huddle.close() }
    var tiles: [HuddleTile]?
    let searchEnd = Date().addingTimeInterval(6)  // the tree can take a moment to appear
    while tiles == nil, Date() < searchEnd {
        tiles = huddle.tiles()
        if tiles == nil { Thread.sleep(forTimeInterval: 0.2) }
    }
    guard let tiles else { throw MeetcapError("no Slack huddle or Teams meeting window found") }
    print("window: \(huddle.source ?? "?")")
    print("participants: " + tiles.map { $0.name + ($0.isSelf ? " (you)" : "") }.joined(separator: ", "))
    let clock = DateFormatter()
    clock.dateFormat = "HH:mm:ss.SSS"
    var last: [String]?
    var polls = 0
    var busy: TimeInterval = 0
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        let start = Date()
        let now = huddle.tiles()
        busy += Date().timeIntervalSince(start)
        polls += 1
        let speaking = now.map { $0.filter(\.speaking).map(\.name) } ?? ["(no call window)"]
        if speaking != last {
            print("\(clock.string(from: start)) speaking: \(speaking.isEmpty ? "-" : speaking.joined(separator: ", "))")
            last = speaking
        }
        Thread.sleep(forTimeInterval: 0.2)
    }
    if polls > 0 { print(String(format: "%d polls, %.0f ms each", polls, busy / Double(polls) * 1000)) }
}
