import Foundation

/// A folder made by `otto start`, whether the meeting is still being recorded or over.
struct Meeting: Equatable {
    var folder: URL
    var title: String
    var start: Date
    /// Nil while it is recorded, and if the recording broke off.
    var ended: Date?

    enum Page: String { case summary = "Summary", transcript = "Transcript", notes = "Notes" }
    enum SummaryState { case written, beingWritten, missing, nothingSaid }

    /// The folder's name, which no other meeting has.
    var id: String { folder.lastPathComponent }
    var summary: URL { folder.appendingPathComponent("summary.md") }
    var notes: URL { folder.appendingPathComponent("notes.md") }
    var transcript: URL { folder.appendingPathComponent("transcript.txt") }
    var speakers: URL { folder.appendingPathComponent("speakers.json") }
    var hasSummary: Bool { Meeting.hasText(summary) }
    /// Whether a Claude session took part, which writes the summary when the meeting ends.
    var hasSession: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(".responder").path) }

    /// Whether the others in the call were told that it is transcribed. Nil if meetcap saw nobody to tell, or need not.
    var othersTold: Bool? {
        struct Notice: Decodable { var told: Bool }
        let data = try? Data(contentsOf: folder.appendingPathComponent("notice.json"))
        return data.flatMap { try? JSONDecoder().decode(Notice.self, from: $0) }?.told
    }

    /// The line under the window's title. `recordingSince` is nil once the meeting is over.
    func status(recordingSince: Date?, now: Date = Date()) -> String {
        if let recordingSince {
            let told = othersTold.map { $0 ? " · the others were told" : " · the others were not told" } ?? ""
            return "Recording for \(RecordingIcon.label(since: recordingSince, now: now))\(told)"
        }
        guard let ended, ended >= start else { return start.formatted(date: .abbreviated, time: .shortened) }
        let range = DateIntervalFormatter()
        range.dateStyle = .medium
        range.timeStyle = .short
        return "Ended · \(range.string(from: start, to: ended))"
    }

    func pages(recording: Bool) -> [Page] {
        let transcript: [Page] = recording || Meeting.hasText(self.transcript) ? [.transcript] : []
        return (recording ? transcript : [.summary] + transcript) + (Meeting.hasText(notes) ? [.notes] : [])
    }

    /// `isWriting`: whether the menu bar app started a summary itself. The meeting's own Claude session starts one when the
    /// meeting ends, and a second one must not get in its way, so for as long as `otto stop` waits,
    /// a missing summary counts as on its way.
    func summaryState(isWriting: Bool, now: Date = Date()) -> SummaryState {
        if hasSummary { return .written }
        if isWriting { return .beingWritten }
        if !Meeting.hasText(transcript) { return .nothingSaid }
        return hasEnded(within: 180, of: now) && hasSession ? .beingWritten : .missing
    }

    private func hasEnded(within seconds: TimeInterval, of now: Date) -> Bool {
        ended.map { now.timeIntervalSince($0) < seconds } ?? false
    }

    /// Whether a Claude session or `otto` still works in the folder of a meeting that is over: one listens or writes the
    /// summary now, or the meeting's session may still be busy with its end. That session holds no lock while it writes, so
    /// a summary that is slow to come gets 15 minutes.
    func isInUse(now: Date = Date()) -> Bool {
        if [".watch-lock", ".summary-lock"].contains(where: { Meeting.isLocked(folder.appendingPathComponent($0)) }) { return true }
        return hasSession && !hasSummary && hasEnded(within: Meeting.hasText(transcript) ? 900 : 180, of: now)
    }

    /// Whether another process holds the lock that `otto` takes on this file.
    private static func isLocked(_ file: URL) -> Bool {
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }  // which also lets go of the lock
        return flock(descriptor, LOCK_SH | LOCK_NB) != 0
    }

    /// Same folder as `otto`: `MEET_ROOT`, else `meetingsDir` in the config file, else `~/Meetings`.
    static var root: URL { root() }

    static func root(environment: [String: String] = ProcessInfo.processInfo.environment,
                     configFile: URL = StartMeeting.configFile) -> URL {
        if let path = environment["MEET_ROOT"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        struct Config: Decodable { var meetingsDir: String? }
        // `otto` refuses a path that isn't full, so this one shows the default rather than guess.
        if let data = try? Data(contentsOf: configFile), let dir = (try? JSONDecoder().decode(Config.self, from: data))?.meetingsDir,
           dir == "~" || dir.hasPrefix("~/") || dir.hasPrefix("/") {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Meetings", isDirectory: true)
    }

    /// Nil for anything without a `meeting.json` (a folder `otto` didn't make) and a dated name.
    init?(folder: URL, calendar: Calendar = .current) {
        // YYYY-MM-DD-HHMM-<slug>
        guard let match = folder.lastPathComponent.wholeMatch(of: /(\d{4})-(\d\d)-(\d\d)-(\d\d)(\d\d)-(.+)/),
              let info = try? Data(contentsOf: folder.appendingPathComponent("meeting.json"))
        else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = DateComponents(year: Int(match.1), month: Int(match.2), day: Int(match.3), hour: Int(match.4), minute: Int(match.5))
        guard let start = gregorian.date(from: parts) else { return nil }

        struct Info: Decodable { var purpose: String?; var unnamed: Bool?; var ended: String? }
        let decoded = try? JSONDecoder().decode(Info.self, from: info)
        var purpose = decoded?.purpose?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        // Started from the menu, the purpose is only the folder's name, the same for all its meetings.
        if decoded?.unnamed == true, let heading = Meeting.heading(folder.appendingPathComponent("summary.md")) {
            purpose = heading
        }
        self.folder = folder
        self.start = start
        // Ended from a reminder, a meeting has only the mark that its end was meant.
        ended = decoded?.ended.flatMap { ISO8601DateFormatter().date(from: $0) }
            ?? Meeting.modified(folder.appendingPathComponent(".stopping"))
        title = purpose.isEmpty ? match.6.replacingOccurrences(of: "-", with: " ") : purpose
    }

    /// The `# ` heading a summary starts with.
    private static func heading(_ file: URL) -> String? {
        guard let line = (try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isNewline).first,
              line.hasPrefix("# ") else { return nil }
        let text = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    private static func modified(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// Moves the meeting to the Trash with everything in it, so that it can be put back.
    func delete(trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let root = folder.deletingLastPathComponent()
        try keepSessionMarks(in: root)
        try trash(folder)
        // `otto` takes the meeting named here for the last one, and would look for its files.
        let current = root.appendingPathComponent(".current")
        let last = (try? String(contentsOf: current, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last, URL(fileURLWithPath: last).lastPathComponent == id { try? FileManager.default.removeItem(at: current) }
    }

    /// Copies the empty files that name the sessions attached to this meeting, with their dates. By them `otto` tells such
    /// a session that its meeting was deleted, instead of answering from another one.
    private func keepSessionMarks(in root: URL) throws {
        let files = FileManager.default
        for name in try files.contentsOfDirectory(atPath: folder.path) where name.hasPrefix(".attached-") {
            let mark = folder.appendingPathComponent(name), kept = root.appendingPathComponent(name)
            if let old = Meeting.modified(kept) {
                guard let date = Meeting.modified(mark), date > old else { continue }
                try files.removeItem(at: kept)
            }
            try files.copyItem(at: mark, to: kept)
        }
    }

    static func hasText(_ file: URL) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0) > 0
    }

    /// Newest first, without the active one and those with nothing to read.
    static func recent(in root: URL = root, limit: Int, active: Meeting? = nil) -> [Meeting] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        // The names start with the date, so only as many folders are opened as the limit needs.
        return Array(names.sorted(by: >).lazy
            .filter { $0 != active?.id }
            .compactMap { Meeting(folder: root.appendingPathComponent($0, isDirectory: true)) }
            .filter { $0.hasSummary || hasText($0.transcript) }
            .prefix(limit))
    }
}
