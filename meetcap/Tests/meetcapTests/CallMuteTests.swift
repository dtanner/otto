// ABOUTME: Tests reading the call's mute button and what being muted does to the mic.
// ABOUTME: Titles are as in a Slack 4.53 huddle.

import Foundation
import Testing

@testable import meetcap

@Test func readsSlacksMuteButton() {
    let slack = MuteButton.slack
    #expect(slack.isMuted(role: "AXButton", title: "Unmute microphone") == true)
    #expect(slack.isMuted(role: "AXButton", title: "Mute microphone") == false)
    #expect(slack.isMuted(role: "AXButton", title: "Leave Huddle") == nil)
    #expect(slack.isMuted(role: "AXStaticText", title: "Unmute microphone") == nil)
}

private let start = Date(timeIntervalSince1970: 1_000_000)

@Test func anUnreadableButtonStaysMutedOnlyForAWhile() {
    var state = MuteState()
    func update(_ reading: MuteState.Reading, _ seconds: Double) -> Bool {
        _ = state.update(reading, at: start.addingTimeInterval(seconds))
        return state.isMuted
    }
    #expect(update(.unreadable, 0) == false)
    #expect(update(.muted, 1) == true)
    #expect(update(.unreadable, 10.9) == true)
    #expect(update(.unreadable, 11) == false)
    #expect(update(.muted, 12) == true)
    #expect(update(.on, 12.2) == false)
    #expect(update(.muted, 13) == true)
    #expect(update(.noCall, 13.2) == false)
}

@Test func audioIsJudgedByWhenItWasHeard() {
    var state = MuteState()
    for (reading, seconds) in [(MuteState.Reading.on, 1.0), (.muted, 2), (.muted, 2.8), (.on, 3)] {
        _ = state.update(reading, at: start.addingTimeInterval(seconds))
    }
    func wasMuted(_ seconds: Double) -> Bool { state.wasMuted(at: start.addingTimeInterval(seconds)) }
    #expect([0.5, 1.9, 2, 2.7, 2.9, 4].map(wasMuted) == [false, false, true, true, false, false])
}

@Test func aMutedFrameIsSilenceOfTheSameLength() {
    let frame = AudioFrame(samples: [0.5, -0.5, 0.1], arrival: Date(timeIntervalSince1970: 5))
    #expect(frame.silenced.samples == [0, 0, 0])
    #expect(frame.silenced.arrival == frame.arrival)
}
