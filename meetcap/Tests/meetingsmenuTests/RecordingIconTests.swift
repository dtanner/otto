// ABOUTME: Tests for the menu bar icon while a meeting is recorded: the time it shows,
// ABOUTME: its color, and when a process id in the meeting folder counts as a recording.

import AppKit
import Foundation
import Testing

@testable import meetingsmenu

@Test func showsHowLongTheMeetingIs() {
    let start = Date(timeIntervalSince1970: 1_000_000)
    let day: TimeInterval = 86_400
    let cases: [(TimeInterval, String)] = [
        (-5, "0s"), (0, "0s"), (59.9, "59s"), (60, "1m"), (3599, "59m"), (3600, "1h"), (day - 1, "23h"), (day, "1d"),
        (7 * day - 1, "6d"), (7 * day, "1w"), (365 * day - 1, "52w"), (365 * day, "1y"), (800 * day, "2y"),
    ]
    for (seconds, label) in cases {
        #expect(RecordingIcon.label(since: start, now: start.addingTimeInterval(seconds)) == label)
    }
}

@MainActor
@Test func recordingKeepsItsColorAndIdleFollowsTheMenuBar() throws {
    let idle = try #require(RecordingIcon.idle), recording = RecordingIcon.recording("24m")
    #expect(idle.isTemplate)
    #expect(!recording.isTemplate)
    #expect(recording.size.width > idle.size.width)
    #expect(recording.accessibilityDescription == "Otto, recording for 24m")
}

@Test func recordingStartsWithItsProcess() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("recording-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(StartMeeting.recording(in: root) == nil)
    try "\(root.path)\n".write(to: root.appendingPathComponent(".current"), atomically: true, encoding: .utf8)
    #expect(StartMeeting.recording(in: root) == nil)

    let pid = root.appendingPathComponent("meetcap.pid"), start = Date(timeIntervalSince1970: 1_000_000)
    try "\(ProcessInfo.processInfo.processIdentifier)\n".write(to: pid, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: start], ofItemAtPath: pid.path)
    #expect(StartMeeting.recording(in: root, bootTime: start.addingTimeInterval(-1))
        == Recording(folder: URL(fileURLWithPath: root.path, isDirectory: true), start: start))
    // Left over from before a power loss, the id may be another program's.
    #expect(StartMeeting.recording(in: root, bootTime: start.addingTimeInterval(1)) == nil)
    #expect(StartMeeting.bootTime < Date())
    #expect(StartMeeting.bootTime > Date(timeIntervalSince1970: 1_000_000_000))
}
