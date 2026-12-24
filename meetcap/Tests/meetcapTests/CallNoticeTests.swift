// ABOUTME: Tests when the notice about the transcription is posted, tried again and given up.
// ABOUTME: Posting itself needs a real huddle, so only its text comparison is tested here.

import Calls
import Foundation
import Testing

@testable import meetcap

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@Test func postsOnceSomeoneElseIsInTheHuddle() {
    var rules = NoticeRules()
    #expect(rules.next(.nothing, inCall: false, at: start) == .none)
    #expect(rules.next(.alone, inCall: true, at: start + 500) == .none)
    #expect(rules.next(.others(canPost: true), inCall: true, at: start + 502) == .post)
    rules.tried(.sent, at: start + 503)
    #expect(rules.isSent)
    #expect(rules.next(.others(canPost: true), inCall: true, at: start + 504) == .none)
}

@Test func triesAgainThenAsksTheUserOnce() {
    var rules = NoticeRules()
    var now = start
    var posts: [TimeInterval] = []
    var asked = 0
    while now < start + 120 {
        switch rules.next(.others(canPost: true), inCall: true, at: now) {
        case .post:
            posts.append(now.timeIntervalSince(start))
            rules.tried(.inUse, at: now)
        case .askUser: asked += 1
        case .none: break
        }
        now += 1
    }
    #expect(posts == [0, 5, 15, 35])
    #expect(asked == 1)
}

@Test func neverPostsTwiceWhenItMayHaveBeenSent() {
    var rules = NoticeRules()
    rules.tried(.unclear, at: start)
    #expect(!rules.isSent)
    #expect(rules.next(.others(canPost: true), inCall: true, at: start + 100) == .askUser)
    #expect(rules.next(.others(canPost: true), inCall: true, at: start + 200) == .none)
}

@Test func asksTheUserInTeamsAndWithoutAWindow() {
    var teams = NoticeRules()
    #expect(teams.next(.alone, inCall: true, at: start) == .none)
    #expect(teams.next(.others(canPost: false), inCall: true, at: start) == .askUser)

    var hidden = NoticeRules()
    #expect(hidden.next(.nothing, inCall: true, at: start) == .none)
    #expect(hidden.next(.nothing, inCall: true, at: start + 59) == .none)
    #expect(hidden.next(.nothing, inCall: false, at: start + 60) == .none)
    #expect(hidden.next(.nothing, inCall: true, at: start + 61) == .none)
    #expect(hidden.next(.nothing, inCall: true, at: start + 121) == .askUser)
    // The window came back, so the others can still be told.
    var teamsLater = hidden
    #expect(hidden.next(.others(canPost: true), inCall: true, at: start + 130) == .post)
    #expect(teamsLater.next(.others(canPost: false), inCall: true, at: start + 130) == .askUser)
    #expect(teamsLater.next(.others(canPost: false), inCall: true, at: start + 132) == .none)
}

@Test func comparesTheTextOfAMessageBox() {
    #expect(HuddleThread.words("\n").isEmpty)
    #expect(HuddleThread.words("\u{FEFF}\n").isEmpty)
    #expect(HuddleThread.isSame("I'm\u{A0}using Otto\n", as: "I'm using Otto"))
    #expect(HuddleThread.isSame("I\u{2019}m using Otto \u{2013} it doesn\u{2019}t\u{2026}\n", as: "I'm using Otto - it doesn't..."))
    #expect(!HuddleThread.isSame("\n", as: "..."))
    #expect(!HuddleThread.isSame("I'm using Otto to transcribe, and", as: "I'm using Otto to transcribe"))
}

@Test func knowsItsOwnTextInTheBox() {
    let curly = standardNotice.replacingOccurrences(of: "'", with: "\u{2019}")
    #expect(curly != standardNotice)
    #expect(HuddleThread.isSame(curly, as: standardNotice))
    let remainder = HuddleThread.remainder
    #expect(remainder(curly, standardNotice) == "")
    #expect(remainder(curly + " can you see my screen\n", standardNotice) == "can you see my screen")
    #expect(remainder("hi " + curly, standardNotice) == "hi")
    let text = "I'm using Otto :wave: to transcribe"
    #expect(remainder("I'm using Otto to transcribe\n", text) == "")
    #expect(remainder("I'm using Otto to transcribe and my own words", text) == nil)
    #expect(remainder("\n", text) == nil)
    #expect(remainder("lunch at noon", text) == nil)
    #expect(remainder("Let me know", standardNotice) == nil)
}

@Test func noticesAnotherCall() {
    var change = CallChange()
    var now = start
    func update(apps: Set<String>, _ title: String?) -> Bool {
        now += 2
        return change.update(apps: apps, title: title, at: now)
    }
    func update(_ inCall: Bool, _ title: String?) -> Bool { update(apps: inCall ? ["slack"] : [], title) }
    #expect(!update(false, nil))
    #expect(!update(true, nil))
    #expect(!update(true, "billing"))
    #expect(!update(true, nil))  // its window is closed
    #expect(!update(false, nil))  // Slack lets go of the mic for a moment
    #expect(!update(true, "billing"))
    #expect(update(true, "ops"))
    #expect(!update(true, "ops"))
    #expect([update(false, nil), update(false, nil), update(false, nil)].filter(\.self).count == 1)
    #expect(!update(true, "billing"))

    // A Teams meeting begins before the huddle is over.
    #expect(update(apps: ["slack", "teams"], nil))
    #expect(!update(apps: ["slack", "teams"], nil))
    #expect(update(apps: ["teams"], nil))
}

@Test func remembersToldThreadsAcrossMeetings() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    var threads = ToldThreads(file: file)
    #expect(threads.entries.isEmpty)
    for number in 0...ToldThreads.limit { threads.add("thread \(number)", isSure: true) }
    threads.add("thread 7", isSure: false)
    let read = ToldThreads(file: file)
    #expect(read.entries.count == ToldThreads.limit)
    #expect(read.isSure("thread 8") && !read.contains("thread 0"))
    #expect(read.contains("thread 7") && !read.isSure("thread 7"))
    threads.remove("thread 7")
    #expect(!ToldThreads(file: file).contains("thread 7"))
}

@Test func namesACallByItsWindow() {
    let slack = { callTitle(ofWindow: $0, bundleID: slackBundleID) }, teams = { callTitle(ofWindow: $0, bundleID: teamsBundleID) }
    #expect(slack("billing - Acme - Slack") == "billing")
    #expect(slack("* billing - Acme - Slack \u{1F50A}") == "billing")
    #expect(slack("") == nil)
    #expect(teams("Billing") == "Billing")
    #expect(teams("Meeting compact view | Billing") == "Billing")
    #expect(teams("Chat | Billing") == nil)
}

@Test func readsTheNoticeSettings() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(Config().callNotice == nil)
    try Data(#"{"callNotice": true, "callNoticeText": "Hi"}"#.utf8).write(to: file)
    let config = try Config.load(from: file)
    #expect(config.callNotice == true && config.callNoticeText == "Hi")
    try Data(#"{"callNoticeText": " "}"#.utf8).write(to: file)
    #expect(throws: MeetcapError.self) { try Config.load(from: file) }
}
