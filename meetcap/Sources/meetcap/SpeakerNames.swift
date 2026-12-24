// ABOUTME: Matches the speakers of the call audio with the names that the call window highlights.
// ABOUTME: Writes them to speakers.json; also `meetcap huddle`, which prints what is read.

import ApplicationServices
import Foundation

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
