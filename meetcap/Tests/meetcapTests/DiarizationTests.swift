// ABOUTME: Tests how the words of an utterance are divided between speakers.
// ABOUTME: Word times are as the speech recognizer gives them: each word lasts until the next one starts.

import Calls
import FluidAudio
import Testing

@testable import meetcap

private func runs(_ words: [(String, Double, Int?)], end: Double) -> [String] {
    let ends = words.dropFirst().map(\.1) + [end]
    let timings = zip(words, ends).map { WordTiming(word: $0.0, startTime: $0.1, endTime: $1) }
    return speakerRuns(words: timings, slots: words.map(\.2)).map { "\($0.slot.map(String.init) ?? "-"): \($0.text)" }
}

@Test func lastWordBeforeAPauseStaysWithItsSpeaker() {
    let words: [(String, Double, Int?)] = [
        ("write", 0, 0), ("the", 0.3, 0), ("ticket", 0.5, 0), ("for", 0.9, 0), ("that.", 1.1, nil),
        ("Thanks,", 2.2, 1), ("I", 2.6, 1), ("think", 2.7, 1), ("we are", 3, 1), ("done.", 3.2, 1),
    ]
    #expect(runs(words, end: 3.4) == ["0: write the ticket for that.", "1: Thanks, I think we are done."])
}

@Test func aLongWordIsNoPause() {
    let words: [(String, Double, Int?)] = [
        ("our", 0, 0), ("own", 0.3, 0), ("infrastructure", 0.6, 0), ("and", 1.5, nil),
        ("then", 1.7, 1), ("we", 2, 1), ("ship.", 2.2, 1),
    ]
    #expect(runs(words, end: 2.6) == ["0: our own infrastructure and", "1: then we ship."])
}

@Test func waitsForALimitedTimeAndLetsTheWorkFinish() async throws {
    #expect(try await waiting(atMost: .seconds(30)) { 5 } == 5)
    await #expect(throws: MeetcapError.self) {
        try await waiting(atMost: .seconds(30)) { throw MeetcapError("no") }
    }
    let (finished, feed) = AsyncStream.makeStream(of: Bool.self)
    let late: Bool? = try await waiting(atMost: .milliseconds(50)) {
        try await Task.sleep(for: .milliseconds(300))
        feed.yield(true)
        return true
    }
    #expect(late == nil)
    #expect(await finished.first { $0 } == true)
}

@Test func firstWordAfterAPauseStaysWithItsSpeaker() {
    let words: [(String, Double, Int?)] = [
        ("anything", 0, 0), ("else", 0.4, 0), ("on", 0.7, 0), ("billing?", 0.9, 0),
        ("One", 2.2, nil), ("question,", 2.5, 1), ("are", 3, 1), ("we", 3.1, 1),
    ]
    #expect(runs(words, end: 3.3) == ["0: anything else on billing?", "1: One question, are we"])
}
