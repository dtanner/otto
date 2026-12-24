// ABOUTME: Tests the meeting window: which pages a meeting has, how its transcript reads, and what changes when it ends.
// ABOUTME: Meetings are folders with the same files `otto` and meetcap write.

import AppKit
import Foundation
import Testing

@testable import meetingsmenu

/// A meeting folder in a temporary folder of its own.
private final class Folder {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("meeting-window-\(UUID().uuidString)")
    let url: URL

    init(_ files: [String: String] = [:]) throws {
        url = root.appendingPathComponent("2026-12-21-1028-otto", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, text) in ["meeting.json": #"{"purpose": "otto"}"#].merging(files, uniquingKeysWith: { $1 }) { try write(name, text) }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ name: String, _ text: String) throws {
        try text.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func meeting() throws -> Meeting { try #require(Meeting(folder: url)) }
}

private let spoken = "[10:28:20] Ted: Hello\n[10:28:34] Speaker 2: Hi Ted\n"

@Test func ordersTranscriptLinesLikeTail() {
    let lines = Transcript("""
        [23:59:50] Ted: one
        [00:00:05] Speaker 1: three: with a colon
        [23:59:58] Ted: two
        not a line
        [00:00:09] Ted: unfinished
        """).lines
    #expect(lines.map(\.text) == ["one", "two", "three: with a colon"])
    #expect(lines.last == Transcript.Line(clock: "00:00:05", speaker: "Speaker 1", text: "three: with a colon"))
    #expect(Transcript("").lines.isEmpty)
    #expect(Transcript("[10:00:00] Ted: no line end").lines.isEmpty)
}

@Test func readsSpeakers() {
    let json = #"{"participants": ["Dan"], "speakers": {"Speaker 1": {"name": "Dan", "source": "auto"}, "Speaker 2": "Priya", "Speaker 3": {}}}"#
    let speakers = Speakers(Data(json.utf8))
    #expect(speakers.names == ["Speaker 1": "Dan", "Speaker 2": "Priya"])
    #expect(speakers.participants == ["Dan"])
    #expect(Speakers(Data("nope".utf8)) == Speakers(nil))
    #expect(Transcript(spoken).text(names: ["Speaker 2": "Priya"]) == "[10:28:20] Ted: Hello\n[10:28:34] Priya: Hi Ted\n")
    #expect(["Speaker 2", "Ted", "Call"].map(Transcript.canRename) == [true, false, false])
}

@Test func numbersSpeakersSharingANameFromTheCallWindow() {
    func shown(_ speakers: String) -> [String: String] { Speakers(Data(#"{"speakers": {\#(speakers)}}"#.utf8)).shownNames }
    let room = #""Speaker 1": {"name": "Conf Room", "source": "auto"}, "Speaker 2": {"name": "Conf Room", "source": "auto"}"#
    #expect(shown(room + #", "Speaker 3": {"name": "Dan", "source": "auto"}"#)
        == ["Speaker 1": "Conf Room (Speaker 1)", "Speaker 2": "Conf Room (Speaker 2)", "Speaker 3": "Dan"])
    // Named by hand twice: one person whose voice was taken for two.
    #expect(shown(#""Speaker 1": {"name": "Priya", "source": "manual"}, "Speaker 2": {"name": "Priya", "source": "manual"}"#)
        == ["Speaker 1": "Priya", "Speaker 2": "Priya"])
    #expect(shown(room.replacingOccurrences(of: #""Speaker 2": {"name": "Conf Room", "source": "auto"}"#,
                                            with: #""Speaker 2": {"name": "Priya", "source": "manual"}"#))
        == ["Speaker 1": "Conf Room", "Speaker 2": "Priya"])
}

@Test func pagesDependOnWhatTheMeetingHas() throws {
    let folder = try Folder()
    #expect(try folder.meeting().pages(recording: true) == [.transcript])
    #expect(try folder.meeting().pages(recording: false) == [.summary])
    try folder.write("transcript.txt", spoken)
    try folder.write("notes.md", "# Notes")
    #expect(try folder.meeting().pages(recording: true) == [.transcript, .notes])
    #expect(try folder.meeting().pages(recording: false) == [.summary, .transcript, .notes])
}

@Test func offersASummaryOnlyWhenNobodyIsWritingOne() throws {
    let folder = try Folder()
    #expect(try folder.meeting().summaryState(isWriting: false) == .nothingSaid)
    try folder.write("transcript.txt", spoken)
    #expect(try folder.meeting().summaryState(isWriting: false) == .missing)
    #expect(try folder.meeting().summaryState(isWriting: true) == .beingWritten)

    // Its own session gets time to write it, if it had one.
    let ended = try #require(ISO8601DateFormatter().date(from: "2026-12-21T10:29:23-06:00"))
    try folder.write("meeting.json", #"{"purpose": "otto", "ended": "2026-12-21T10:29:23-06:00"}"#)
    #expect(try folder.meeting().summaryState(isWriting: false, now: ended + 10) == .missing)
    #expect(try !folder.meeting().hasSession)
    try folder.write(".responder", "session")
    #expect(try folder.meeting().hasSession)
    #expect(try folder.meeting().summaryState(isWriting: false, now: ended + 10) == .beingWritten)
    #expect(try folder.meeting().summaryState(isWriting: false, now: ended + 170) == .beingWritten)
    #expect(try folder.meeting().summaryState(isWriting: false, now: ended + 190) == .missing)
    try folder.write("summary.md", "# Done")
    #expect(try folder.meeting().summaryState(isWriting: true) == .written)
}

/// Ended from a reminder, the meeting gets no `ended` in its meeting.json, but its session writes a summary all the same.
@Test func aMeetingEndedFromAReminderWaitsForItsSession() throws {
    let folder = try Folder(["transcript.txt": spoken, ".responder": "session"])
    #expect(try folder.meeting().summaryState(isWriting: false) == .missing)
    try folder.write(".stopping", "")
    let meeting = try folder.meeting()
    #expect(meeting.summaryState(isWriting: false) == .beingWritten)
    #expect(meeting.status(recordingSince: nil).hasPrefix("Ended"))
}

@Test func statusSaysWhetherAndHowLong() throws {
    let folder = try Folder()
    var meeting = try folder.meeting()
    #expect(meeting.ended == nil)
    #expect(meeting.status(recordingSince: meeting.start, now: meeting.start + 3700) == "Recording for 1h")
    // A recording that broke off has no end.
    #expect(!meeting.status(recordingSince: nil).contains("Ended"))
    meeting.ended = meeting.start + 23 * 60
    let status = meeting.status(recordingSince: nil)
    #expect(status.hasPrefix("Ended") && status.contains("10:28") && status.contains("10:51"))
}

@Test func listsMeetingsWithoutASummaryButNotTheActiveOne() throws {
    let folder = try Folder(["transcript.txt": spoken])
    #expect(Meeting.recent(in: folder.root, limit: 10).map(\.id) == ["2026-12-21-1028-otto"])
    #expect(try Meeting.recent(in: folder.root, limit: 10, active: folder.meeting()).isEmpty)
}

@Test func opensTheWindowUnlessTurnedOff() throws {
    let folder = try Folder()
    let file = folder.url.appendingPathComponent("config.json")
    #expect(StartMeeting.showsWindow(in: file))
    try folder.write("config.json", #"{"showMeetingWindow": false}"#)
    #expect(!StartMeeting.showsWindow(in: file))
}

@MainActor @Test func theWindowFollowsTheMeeting() throws {
    let folder = try Folder()
    var since: Date? = Date() - 125
    let controller = MeetingWindow(meeting: try folder.meeting(), recordingStart: { _ in since })
    defer { controller.close() }
    let buttons = { controller.window?.toolbar?.items.map(\.label) ?? [] }
    #expect(controller.shownPage == .transcript)
    #expect(controller.transcript.isHidden)
    #expect(buttons().contains("End Meeting"))

    try folder.write("transcript.txt", spoken)
    controller.refresh()
    #expect(!controller.transcript.isHidden)
    #expect(controller.transcript.text.string == "Ted  10:28:20\nHello\nSpeaker 2  10:28:34\nHi Ted\n")

    // A name replaces the number, and a line of the same speaker joins the turn.
    try folder.write("speakers.json", #"{"speakers": {"Speaker 2": {"name": "Priya"}}}"#)
    try folder.write("transcript.txt", spoken + "[10:28:40] Speaker 2: Bye\n")
    controller.refresh()
    #expect(controller.transcript.text.string == "Ted  10:28:20\nHello\nPriya  10:28:34\nHi Ted\nBye\n")

    // Another meeting's window has its own buttons.
    let over = MeetingWindow(meeting: try folder.meeting(), recordingStart: { _ in nil })
    defer { over.close() }
    #expect(over.window?.toolbar?.items.map(\.label).contains("End Meeting") == false)
    #expect(buttons().contains("End Meeting"))

    #expect(controller.window?.subtitle == "Recording for 2m")

    since = nil
    try folder.write("meeting.json", #"{"purpose": "otto", "ended": "2026-12-21T10:51:23-06:00"}"#)
    controller.refresh()
    #expect(controller.window?.subtitle.hasPrefix("Ended") == true)
    #expect(controller.pages == [.summary, .transcript])
    #expect(controller.shownPage == .transcript)
    #expect(!buttons().contains("End Meeting"))
}

@MainActor @Test func aMeetingInUseCannotBeDeleted() throws {
    let folder = try Folder(["transcript.txt": spoken])
    var since: Date? = Date()
    let controller = MeetingWindow(meeting: try folder.meeting(), recordingStart: { _ in since })
    defer { controller.close() }
    let button = try #require(controller.window?.toolbar?.items.first { $0.label == "Delete Meeting" })
    #expect(!button.isEnabled)

    // The meeting's Claude session gets time to write the summary.
    since = nil
    try folder.write(".responder", "session")
    try folder.write("meeting.json", #"{"ended": "\#(ISO8601DateFormatter().string(from: Date()))"}"#)
    controller.refresh()
    #expect(!button.isEnabled)

    try folder.write("summary.md", "# Otto")
    controller.refresh()
    #expect(button.isEnabled)
    controller.isWriting = true
    #expect(!button.isEnabled)
}

@Test func aMeetingIsInUseWhileSomethingWorksInIt() throws {
    let folder = try Folder([".responder": "session", ".summary-lock": ""])
    #expect(try !folder.meeting().isInUse())
    let lock = open(folder.url.appendingPathComponent(".summary-lock").path, O_RDWR)
    #expect(flock(lock, LOCK_EX) == 0)
    #expect(try folder.meeting().isInUse())
    close(lock)
    #expect(try !folder.meeting().isInUse())

    // The session handles the end of the meeting, also if nothing was said.
    let ended = Date(timeIntervalSince1970: 1_800_000_000)
    try folder.write("meeting.json", #"{"ended": "\#(ISO8601DateFormatter().string(from: ended))"}"#)
    #expect(try folder.meeting().isInUse(now: ended + 60))
    #expect(try !folder.meeting().isInUse(now: ended + 200))
    try folder.write("transcript.txt", spoken)
    #expect(try folder.meeting().isInUse(now: ended + 800))
    #expect(try !folder.meeting().isInUse(now: ended + 1000))
}

@Test func deletingAMeetingKeepsTheMarksOfItsSessions() throws {
    let folder = try Folder([".attached-a": "", ".attached-b": ""])
    let kept = { (name: String) in folder.root.appendingPathComponent(name) }
    let date = { (file: URL) in try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date }
    // Session b was attached to a meeting deleted before, and later than to this one.
    try "".write(to: kept(".attached-b"), atomically: true, encoding: .utf8)
    let later = Date(timeIntervalSinceNow: 1000)
    try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: kept(".attached-b").path)
    let before = try date(kept(".attached-b"))
    try folder.meeting().delete { _ in }
    #expect(try date(kept(".attached-a")) == date(folder.url.appendingPathComponent(".attached-a")))
    #expect(try date(kept(".attached-b")) == before)
}

@Test func deletingTheLastMeetingForgetsIt() throws {
    let folder = try Folder()
    let current = folder.root.appendingPathComponent(".current")
    var trashed: [URL] = []
    for (last, isKept) in [("2026-12-22-0900-other", true), (folder.url.lastPathComponent, false)] {
        try "\(folder.root.appendingPathComponent(last).path)\n".write(to: current, atomically: true, encoding: .utf8)
        try folder.meeting().delete { trashed.append($0) }
        #expect(FileManager.default.fileExists(atPath: current.path) == isKept)
    }
    #expect(trashed.map(\.lastPathComponent) == [folder.url.lastPathComponent, folder.url.lastPathComponent])
}

@Test func aMeetingThatCannotBeTrashedStaysTheLastOne() throws {
    let folder = try Folder()
    let current = folder.root.appendingPathComponent(".current")
    try folder.url.path.write(to: current, atomically: true, encoding: .utf8)
    #expect(throws: CocoaError.self) { try folder.meeting().delete { _ in throw CocoaError(.fileWriteNoPermission) } }
    #expect(FileManager.default.fileExists(atPath: current.path))
}

@MainActor @Test func startsASessionInTheChosenFolder() throws {
    let folder = try Folder()
    for since in [Date(), nil] {
        let controller = MeetingWindow(meeting: try folder.meeting(), recordingStart: { _ in since })
        defer { controller.close() }
        var picked: [String?] = []
        controller.onSession = { picked.append($0) }
        let item = controller.window?.toolbar?.items.first { $0.label == "Start Claude Session" } as? NSMenuToolbarItem
        let menu = try #require(item?.menu)
        let folders = try #require(menu.delegate as? FolderMenu)
        folders.fill(menu, folders: ["Billing"], recent: [URL(fileURLWithPath: "/code/app")])
        for title in ["No Folder", "Billing", "app"] {
            menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
        }
        #expect(picked == [nil, "Billing", "/code/app"])
    }
}

@MainActor @Test func copyingSaysSoAndKeepsTheClipboardWhenThereIsNothing() throws {
    let folder = try Folder()
    let clipboard = NSPasteboard.withUniqueName()
    defer { clipboard.releaseGlobally() }
    clipboard.setString("before", forType: .string)
    let controller = MeetingWindow(meeting: try folder.meeting(), recordingStart: { _ in Date() })
    defer { controller.close() }
    controller.copyShownPage(to: clipboard)
    #expect(controller.confirmation.label.stringValue == "Nothing to copy")
    #expect(clipboard.string(forType: .string) == "before")

    try folder.write("transcript.txt", spoken)
    controller.refresh()
    controller.copyShownPage(to: clipboard)
    #expect(controller.confirmation.label.stringValue == "Transcript copied")
    #expect(clipboard.string(forType: .string) == spoken)
}

@MainActor @Test func aLiveTranscriptStaysAtItsEnd() {
    let line = "[10:00:00] Ted: A line that is long enough to need more rows of text once the window gets narrow\n"
    let view = TranscriptView()
    let atEnd = { view.documentVisibleRect.maxY >= view.text.frame.maxY - 40 }
    // A window opened in the middle of a meeting fills the view before it has a size.
    view.show(Transcript(String(repeating: line, count: 200)), names: [:], follow: true)
    view.frame = NSRect(x: 0, y: 0, width: 760, height: 700)
    #expect(view.text.frame.height > 2000 && atEnd())
    view.setFrameSize(NSSize(width: 420, height: 700))
    #expect(atEnd())
    view.show(Transcript(String(repeating: line, count: 201)), names: [:], follow: true)
    #expect(atEnd())

    let over = TranscriptView()
    over.show(Transcript(String(repeating: line, count: 200)), names: [:], follow: false)
    over.frame = view.frame
    #expect(over.documentVisibleRect.minY <= 0)
}

@MainActor @Test func clickingASpeakerAsksForTheName() {
    let view = TranscriptView()
    var asked: [String] = []
    view.onSpeaker = { asked.append($0) }
    view.show(Transcript(spoken), names: ["Speaker 2": "Priya"], follow: false)
    let text = view.text.string as NSString
    let link = { view.text.textStorage?.attribute(.link, at: text.range(of: $0).location, effectiveRange: nil) }
    #expect(link("Ted") == nil)
    #expect(link("Priya") as? String == "Speaker 2")
    _ = view.textView(view.text, clickedOnLink: "Speaker 2", at: 0)
    #expect(asked == ["Speaker 2"])
}

@Test func saysWhetherTheOthersWereTold() throws {
    let folder = try Folder()
    let status = { try folder.meeting().status(recordingSince: Date()) }
    #expect(try !status().contains("told"))
    try folder.write("notice.json", #"{"told": false}"#)
    #expect(try status().hasSuffix("the others were not told"))
    try folder.write("notice.json", #"{"told": true}"#)
    #expect(try status().hasSuffix("the others were told"))
    #expect(try !folder.meeting().status(recordingSince: nil).contains("told"))
}
