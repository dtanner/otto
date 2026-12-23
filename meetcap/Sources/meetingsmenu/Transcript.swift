// ABOUTME: Reads a meeting's transcript.txt and speakers.json into lines to show, each with its speaker's name.
// ABOUTME: Orders lines and finds names the same way as `otto tail`.

import Foundation

struct Transcript: Equatable {
    struct Line: Equatable {
        var clock: String
        /// As in the file: the user's name, "Speaker 2" or "Call".
        var speaker: String
        var text: String
    }

    var lines: [Line]

    /// Lines land slightly out of order and carry no date, so they are sorted by time, and a jump back of more than
    /// 12 hours is midnight. An unfinished last line is left out.
    init(_ text: String) {
        let halfDay = 12 * 3600, day = 24 * 3600
        var found: [(at: Int, line: Line)] = [], midnight = 0, last: Int?
        for line in text[..<(text.lastIndex(of: "\n") ?? text.startIndex)].split(separator: "\n") {
            guard let match = line.wholeMatch(of: /\[((\d\d):(\d\d):(\d\d))\] ([^:]+): (.*)/),
                  let hour = Int(match.2), let minute = Int(match.3), let second = Int(match.4) else { continue }
            var at = midnight + hour * 3600 + minute * 60 + second
            if let last, last - at > halfDay {
                midnight += day
                at += day
            } else if let last, at - last > halfDay, midnight > 0 {
                at -= day  // a late line from before midnight
            }
            last = max(last ?? at, at)
            found.append((at, Line(clock: String(match.1), speaker: String(match.5), text: String(match.6))))
        }
        lines = found.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element.line)
    }

    /// Only the numbered speakers of the call can be given a name.
    static func canRename(_ speaker: String) -> Bool { speaker.wholeMatch(of: /Speaker \d+/) != nil }

    /// For the clipboard, in the form of the file.
    func text(names: [String: String]) -> String {
        lines.map { "[\($0.clock)] \(names[$0.speaker] ?? $0.speaker): \($0.text)\n" }.joined()
    }
}

/// Who is who in a meeting, from its speakers.json.
struct Speakers: Equatable {
    var names: [String: String] = [:]
    /// The speakers whose name came from the call window, not from a person.
    private var automatic: Set<String> = []
    /// The people the call window showed.
    var participants: [String] = []

    init(_ data: Data?) {
        guard let data, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        for (speaker, entry) in root["speakers"] as? [String: Any] ?? [:] {
            let name = (entry as? [String: Any])?["name"] ?? entry
            if let name = name as? String, !name.isEmpty { names[speaker] = name }
            if (entry as? [String: Any])?["source"] as? String == "auto" { automatic.insert(speaker) }
        }
        participants = (root["participants"] as? [Any] ?? []).compactMap { $0 as? String }
    }

    /// Names to show. People sharing a room are one participant in the call window, so a name found there for several
    /// speakers keeps their numbers: "Conf Room (Speaker 2)".
    var shownNames: [String: String] {
        let uses = Dictionary(grouping: names.values) { $0 }.mapValues(\.count)
        return names.reduce(into: [:]) { shown, entry in
            let (speaker, name) = entry
            shown[speaker] = automatic.contains(speaker) && uses[name, default: 0] > 1 ? "\(name) (\(speaker))" : name
        }
    }
}
