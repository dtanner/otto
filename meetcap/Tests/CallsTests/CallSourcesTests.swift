// ABOUTME: Tests which windows of Slack and Teams count as a call, and when the mic says that it ended.
// ABOUTME: The window titles are those of real calls, with made-up names.

import Foundation
import Testing

@testable import Calls

// Signs that Slack adds to the title of a window.
private let house = "\u{1F3E0}", loudspeaker = "\u{1F50A}", microphone = "\u{1F3A4}"

@Test func findsTheSlackHuddleWindow() {
    let slack = SlackCalls()
    let main = "billing (Channel) - Acme Analytics - Slack [Main] \(house)"
    #expect(slack.state(windowTitles: ["billing - Acme Analytics - Slack", main]) == .call(title: "billing"))
    #expect(slack.state(windowTitles: [main, "Priya Shah - Acme - Slack \(loudspeaker)"]) == .call(title: "Priya Shah"))
    #expect(slack.state(windowTitles: ["Priya Shah (she/her) - Acme - Slack", main]) == .call(title: "Priya Shah (she/her)"))
    // Joining: the window has no name yet.
    #expect(slack.state(windowTitles: ["- Acme Analytics - Slack", main]) == .none)
    #expect(slack.state(windowTitles: ["Slack - Huddle Preview", main]) == .none)
}

@Test func slackWithoutAHuddleWindowIsNoCall() {
    let slack = SlackCalls()
    #expect(slack.state(windowTitles: []) == .none)
    #expect(slack.state(windowTitles: ["billing (Channel) - Acme - Slack \(loudspeaker)"]) == .none)
    #expect(slack.state(windowTitles: ["Threads - Acme - Slack"]) == .none)
    #expect(slack.state(windowTitles: ["billing (Channel) - Acme - Slack [Main] \(house)\(microphone)"]) == .none)
    // A second ordinary window.
    #expect(slack.state(windowTitles: ["Threads - Acme - Slack [Main] \(house)", "ops (Channel) - Acme - Slack"]) == .none)
    #expect(slack.state(windowTitles: ["Threads - Acme - Slack", "ops (Channel) - Acme - Slack [Main]"]) == .none)
    #expect(slack.state(windowTitles: ["Priya Shah (DM) - Acme - Slack", "ops (Channel) - Acme - Slack [Main]"]) == .none)
}

@Test func followsATeamsMeetingFromJoiningToTheCompactView() {
    var teams = TeamsCalls()
    let chat = "Chat | Forecast"
    #expect(teams.state(windowTitles: [chat]) == .none)
    #expect(teams.state(windowTitles: ["teams.microsoft.com/v2/", chat]) == .none)
    #expect(teams.state(windowTitles: ["Microsoft Teams - New Window", chat]) == .none)
    #expect(teams.state(windowTitles: ["Meeting join | Stand-up", chat]) == .joining)
    #expect(teams.state(windowTitles: ["Stand-up", chat]) == .call(title: "Stand-up"))
    #expect(teams.state(windowTitles: ["Meeting compact view | Stand-up", "Sharing control bar", chat]) == .call(title: "Stand-up"))
    #expect(teams.state(windowTitles: ["Sharing control bar", chat]) == .none)
}

@Test func aTeamsMeetingMayHaveABarInItsName() {
    var teams = TeamsCalls()
    #expect(teams.state(windowTitles: ["Platform | Weekly"]) == .none)
    #expect(teams.state(windowTitles: ["Meeting join | Platform | Weekly"]) == .joining)
    #expect(teams.state(windowTitles: ["Chat | Forecast", "Platform | Weekly"]) == .call(title: "Platform | Weekly"))
}

@Test func watchesOnlyTheChosenAppsAndOnlyWhileTheyUseTheMic() async {
    let slack = SlackCalls().bundleID, teams = TeamsCalls().bundleID
    let titles: @Sendable (String) -> [String] = {
        $0 == slack ? ["billing - Acme - Slack", "ops (Channel) - Acme - Slack [Main]"] : ["Stand-up"]
    }
    func read(_ apps: [String], mic: Set<String>) async -> CallReading {
        await CallWatcher(apps: apps, holdingMic: { mic.intersection($0) }, windowTitles: titles).read()
    }
    #expect(await read([teams, slack], mic: []) == CallReading())
    #expect(await read([teams, slack], mic: [slack])
        == CallReading(apps: [slack], call: Call(name: "slack-huddle", title: "billing")))
    #expect(await read([teams], mic: [slack, teams])
        == CallReading(apps: [teams], call: Call(name: "teams-meeting", title: "Stand-up")))
    #expect(await read(["us.zoom.xos"], mic: ["us.zoom.xos"]) == CallReading(apps: ["us.zoom.xos"]))
}

@Test func onlyALongGapEndsTheMicHold() {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var hold = MicHold()
    #expect(hold.update(isHeld: false, at: start) == nil)
    #expect(hold.update(isHeld: true, at: start + 1) == start + 1)
    #expect(hold.update(isHeld: false, at: start + 2) == start + 1)
    #expect(hold.update(isHeld: true, at: start + 3) == start + 1)
    // The Mac slept, and the call app needs a moment.
    #expect(hold.update(isHeld: false, at: start + 5000) == start + 1)
    #expect(hold.update(isHeld: false, at: start + 5002) == start + 1)
    #expect(hold.update(isHeld: false, at: start + 5003) == nil)
    #expect(hold.update(isHeld: true, at: start + 5010) == start + 5010)
}

@Test func theRecorderWaitsLongerThanTheWatcher() {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var watcher = MicHold(since: start), recorder = MicHold(since: start, longestGap: MicHold.longestGapInMeeting)
    for second in 0..<6 {
        let now = start + TimeInterval(second)
        #expect((watcher.update(isHeld: false, at: now) == nil) == (second >= 3))
        #expect(recorder.update(isHeld: false, at: now) == start)
    }
    #expect(recorder.update(isHeld: false, at: start + 6) == nil)
}
