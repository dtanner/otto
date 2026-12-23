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

@Test func anUnreadableButtonStaysMutedOnlyForAMoment() {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var state = MuteState()
    func update(_ reading: Bool?, _ seconds: Double) -> Bool {
        _ = state.update(reading, at: start.addingTimeInterval(seconds))
        return state.isMuted
    }
    #expect(update(nil, 0) == false)
    #expect(update(true, 1) == true)
    #expect(update(nil, 2.5) == true)
    #expect(update(true, 2.7) == true)
    #expect(update(nil, 4.6) == true)
    #expect(update(nil, 4.8) == false)
    #expect(update(true, 5) == true)
    #expect(update(false, 5.2) == false)
}

@Test func aMutedFrameIsSilenceOfTheSameLength() {
    let frame = AudioFrame(samples: [0.5, -0.5, 0.1], arrival: Date(timeIntervalSince1970: 5))
    #expect(frame.silenced.samples == [0, 0, 0])
    #expect(frame.silenced.arrival == frame.arrival)
}
