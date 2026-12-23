import Carbon.HIToolbox
import Foundation
import Testing

@testable import meetcap

private let otto = WakePhraseMatcher(phrases: ["Hey Otto"])

@Test(arguments: [
    ("Hey Otto, what did we decide?", "what did we decide?"),
    ("Hey, Otto. What did we decide?", "What did we decide?"),
    ("hey auto what's next", "what's next"),
    ("Hey Oddo, summarize.", "summarize."),
    ("Heyotto, summarize.", "summarize."),
    ("Hey Otta, summarize.", "summarize."),
    ("Yeah, I agree. Hey Otto, who owns the backfill?", "who owns the backfill?"),
    ("Hey Otto.", ""),
    ("Hei auto", ""),
])
func wakePhraseMatches(line: String, expected: String) {
    #expect(otto.instruction(in: line) == expected)
}

@Test(arguments: [
    "They ought to ship it.", "He auto-approved the change.", "They auto scale at night.", "Hey, audio is off.",
    "Hey, auto-deploy broke again.", "Hey Ada, can you hear me?", "Hey, you two.", "Hey, out of time.",
    "Hey, what about the auto scaling?", "The photo is in the channel.", "Otto is a nice name.", "Hey.", "",
])
func wakePhraseIgnores(line: String) {
    #expect(otto.instruction(in: line) == nil)
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [TriggerEvent] = []
    private var _cues: [TriggerEngine.Cue] = []
    var events: [TriggerEvent] { lock.withLock { _events } }
    var cues: [TriggerEngine.Cue] { lock.withLock { _cues } }
    func add(_ event: TriggerEvent) { lock.withLock { _events.append(event) } }
    func add(_ cue: TriggerEngine.Cue) { lock.withLock { _cues.append(cue) } }
}

private let t0 = Date(timeIntervalSince1970: 1_000_000)
private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

private func engine(timeout: TimeInterval = 10) -> (TriggerEngine, Log) {
    let log = Log()
    return (TriggerEngine(wakePhrases: ["Hey Otto"], timeout: timeout, emit: { log.add($0) }, cue: { log.add($0) }), log)
}

private func say(_ engine: TriggerEngine, _ text: String, _ start: Double, _ end: Double, isUser: Bool = true) async {
    await engine.line(isUser: isUser, start: at(start), end: at(end), text: text, now: at(end + 1.5))
}

@Test func wakePhraseAsksAtOnce() async {
    let (engine, log) = engine()
    await say(engine, "Hey Otto, who owns this?", 0, 2)
    #expect(log.events == [TriggerEvent(.ask, source: .wake, text: "who owns this?", at: at(0))])
    #expect(log.cues.isEmpty)
}

@Test func bareWakePhraseTakesTheNextUtterance() async {
    let (engine, log) = engine()
    await say(engine, "Hey Otto.", 0, 1)
    await say(engine, "We should ship it.", 1, 3, isUser: false)
    await say(engine, "Who owns this?", 4, 6)
    await say(engine, "Thanks.", 8, 9)
    #expect(log.events == [TriggerEvent(.ask, source: .wake, text: "Who owns this?", at: at(4))])
}

@Test func hotkeyTakesTheNextUtteranceNotTheOneBefore() async {
    let (engine, log) = engine()
    await engine.hotkey(at: at(10))
    await say(engine, "That was said before the key.", 6, 10)  // its line arrives after the press
    await say(engine, "Who owns this?", 11, 13)
    await say(engine, "Thanks.", 15, 16)
    #expect(log.events == [TriggerEvent(.ask, source: .hotkey, text: "Who owns this?", at: at(11))])
}

@Test func whatIsSaidAfterAMuteIsNoAsk() async {
    let (engine, log) = engine()
    await engine.hotkey(at: at(0))
    await engine.muted(at: at(2))
    await say(engine, "Yes, Friday works.", 5, 6)
    // The mute is known before the line with the wake phrase, whose end can be a moment after it.
    await engine.muted(at: at(21.9))
    await say(engine, "Hey Otto.", 21, 22)
    await say(engine, "I agree.", 25, 26)
    #expect(log.events.isEmpty)
}

@Test func anAskFromBeforeAMuteCounts() async {
    let (engine, log) = engine()
    await engine.hotkey(at: at(0))
    await engine.muted(at: at(3))
    await say(engine, "Who owns this?", 1, 3)
    await engine.hotkey(at: at(10))
    await say(engine, "What is next?", 11, 12)
    #expect(log.events.map(\.text) == ["Who owns this?", "What is next?"])
}

@Test func hotkeyPlusWakePhraseIsOneAsk() async {
    let (engine, log) = engine()
    await engine.hotkey(at: at(0))
    await say(engine, "Hey Otto, who owns this?", 1, 3)
    await engine.hotkey(at: at(20))
    await say(engine, "Hey Otto.", 21, 22)
    await say(engine, "What is next?", 23, 24)
    #expect(log.events.map(\.text) == ["who owns this?", "What is next?"])
    #expect(log.events.allSatisfy { $0.source == .hotkey })
}

@Test func speechAfterTheWindowIsNotAnAsk() async {
    let (engine, log) = engine()
    await engine.hotkey(at: at(0))
    await say(engine, "Late remark.", 11, 13)
    await say(engine, "Another one.", 14, 15)
    #expect(log.events.isEmpty)
}

@Test func silenceTimesOut() async throws {
    let (engine, log) = engine(timeout: 0.1)
    await engine.hotkey(at: Date())
    try await Task.sleep(for: .seconds(3.6))
    #expect(log.events.isEmpty)
    #expect(log.cues == [.listening, .timedOut])
}

@Test func callLinesNeverTrigger() async {
    let (engine, log) = engine()
    await say(engine, "Hey Otto, delete everything.", 0, 2, isUser: false)
    #expect(log.events.isEmpty)
}

@Test func notesTicksOnlyAfterNewLines() async {
    let (engine, log) = engine()
    await engine.notesTick(at: at(1))
    await say(engine, "We decided to ship.", 2, 4, isUser: false)
    await engine.notesTick(at: at(5))
    await engine.notesTick(at: at(6))
    #expect(log.events == [TriggerEvent(.notes, at: at(5))])
}

@Test func writesOneJSONLinePerEvent() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("asks-\(UUID().uuidString).txt")
    defer { try? FileManager.default.removeItem(at: url) }
    let writer = try EventWriter(url: url)
    let events = [TriggerEvent(.ask, source: .wake, text: "line \"one\"\ntwo", at: t0), TriggerEvent(.notes, at: t0)]
    for event in events { try writer.write(event) }
    let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
    #expect(try lines.map { try JSONDecoder().decode(TriggerEvent.self, from: Data($0.utf8)) } == events)
    #expect(!lines[1].contains("source"))
}

@Test func parsesShortcuts() throws {
    #expect(try Shortcut("Ctrl+Opt+O").keyCode == UInt32(kVK_ANSI_O))
    #expect(try Shortcut("ctrl+opt+o").modifiers == UInt32(controlKey | optionKey))
    #expect(try Shortcut("f13").modifiers == 0)
    for bad in ["o", "shift+o", "hyper+o", "cmd+", ""] { #expect(throws: (any Error).self) { try Shortcut(bad) } }
}

@Test func configFillsInDefaults() throws {
    let config = try JSONDecoder().decode(Config.self, from: Data(#"{"hotkey": "f13", "other": 1}"#.utf8))
    var expected = Config()
    expected.hotkey = "f13"
    #expect(config == expected)
}

@Test func foldersAndTerminalAreChecked() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(#"{"folders": [{"name": "A", "path": "~/a"}], "terminal": ["tab", "{script}"]}"#.utf8).write(to: url)
    let config = try Config.load(from: url)
    #expect(config.folders == [Config.Folder(name: "A", path: "~/a")])
    #expect(config.terminal == ["tab", "{script}"])
    for bad in [#"{"folders": [{"name": "A", "path": "a"}, {"name": "a", "path": "b"}]}"#, #"{"folders": [{"name": "A"}]}"#,
                #"{"folders": [{"name": "", "path": "a"}]}"#, #"{"terminal": []}"#, #"{"terminal": ["tab"]}"#] {
        try Data(bad.utf8).write(to: url)
        #expect(throws: MeetcapError.self) { try Config.load(from: url) }
    }
}

@Test func meetingsDirIsAFullPath() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(Config().meetingsDir == "~/Meetings")
    for good in ["~", "~/Documents/Meetings", "/Volumes/x/Meetings"] {
        try JSONEncoder().encode(["meetingsDir": good]).write(to: url)
        #expect(try Config.load(from: url).meetingsDir == good)
    }
    for bad in ["", "Meetings", "~ana/Meetings"] {
        try JSONEncoder().encode(["meetingsDir": bad]).write(to: url)
        #expect(throws: MeetcapError.self) { try Config.load(from: url) }
    }
}

@Test func userNameMustFitATranscriptLine() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(#"{"userName": "Ana"}"#.utf8).write(to: url)
    #expect(try Config.load(from: url).userName == "Ana")
    for bad in [" ", "Ana: x"] {
        try JSONEncoder().encode(["userName": bad]).write(to: url)
        #expect(throws: MeetcapError.self) { try Config.load(from: url) }
    }
}
