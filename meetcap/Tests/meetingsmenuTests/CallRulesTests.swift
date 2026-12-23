// ABOUTME: Tests when automatic call recording starts a meeting, second by second.
// ABOUTME: Also which call apps it watches.

import Calls
import Foundation
import Testing

@testable import meetingsmenu

private let slack = "com.tinyspeck.slackmacgap"
private let huddle = Call(name: "slack-huddle", title: "billing")
private let standup = Call(name: "teams-meeting", title: "Stand-up")
private let quiet = CallReading()
private let mic = CallReading(apps: [slack])

private func during(_ call: Call) -> CallReading { CallReading(apps: [slack], call: call) }

/// Feeds the rules one reading a second.
private struct Clock {
    var rules = CallRules()
    var now = Date(timeIntervalSince1970: 1_000_000)

    /// The steps taken, with the second they came at.
    mutating func run(_ reading: CallReading, seconds: Int, active: CallRules.Active = .none) -> [Int: CallRules.Step] {
        var steps: [Int: CallRules.Step] = [:]
        for second in 0..<seconds {
            steps[second] = rules.check(reading, active: active, at: now)
            now += 1
        }
        return steps
    }
}

@Test func recordsEachCallOnce() {
    var clock = Clock()
    #expect(clock.run(quiet, seconds: 5).isEmpty)
    #expect(clock.run(during(huddle), seconds: 60) == [3: .record(huddle)])
    // A second call before the first is over belongs to the same meeting.
    #expect(clock.run(during(standup), seconds: 60).isEmpty)
    #expect(clock.run(quiet, seconds: 4).isEmpty)
    #expect(clock.run(during(huddle), seconds: 10) == [3: .record(huddle)])
}

@Test func lettingGoOfTheMicForAMomentIsTheSameCall() {
    var clock = Clock()
    #expect(clock.run(mic, seconds: 3).isEmpty)
    #expect(clock.run(quiet, seconds: 1).isEmpty)
    #expect(clock.run(during(huddle), seconds: 10) == [1: .record(huddle)])
    #expect(clock.run(quiet, seconds: 2).isEmpty)
    #expect(clock.run(during(huddle), seconds: 60).isEmpty)
}

@Test func leavesAMeetingThatIsAlreadyRecordingAlone() {
    var clock = Clock()
    #expect(clock.run(during(huddle), seconds: 10, active: .going).isEmpty)
    // It ended, and the call goes on.
    #expect(clock.run(during(huddle), seconds: 60).isEmpty)
}

@Test func waitsForTheLastMeetingToFinish() {
    var clock = Clock()
    #expect(clock.run(during(huddle), seconds: 10, active: .ending).isEmpty)
    #expect(clock.run(during(huddle), seconds: 10) == [0: .record(huddle)])
}

@Test func theJoinScreenIsNoCall() {
    var clock = Clock()
    #expect(clock.run(CallReading(apps: [slack], isJoining: true), seconds: 300).isEmpty)
    #expect(clock.run(during(standup), seconds: 10) == [1: .record(standup)])
}

@Test func saysOnceThatItFoundNoCallWindow() {
    var clock = Clock()
    #expect(clock.run(mic, seconds: 20).isEmpty)  // a voice message
    #expect(clock.run(quiet, seconds: 4).isEmpty)
    #expect(clock.run(mic, seconds: 300) == [30: .notRecognized(apps: [slack])])
    // The window can still turn up.
    #expect(clock.run(during(huddle), seconds: 10) == [1: .record(huddle)])
    #expect(clock.run(quiet, seconds: 4).isEmpty)
    #expect(clock.run(mic, seconds: 300, active: .going).isEmpty)
}

@Test func readsTheCallApps() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("config-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(Set(StartMeeting.callApps(in: file)) == [slack, "com.microsoft.teams2"])
    try #"{"callApps": ["us.zoom.xos"]}"#.write(to: file, atomically: true, encoding: .utf8)
    #expect(StartMeeting.callApps(in: file) == ["us.zoom.xos"])
}
