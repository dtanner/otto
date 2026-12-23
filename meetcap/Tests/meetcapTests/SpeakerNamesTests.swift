import Calls
import Foundation
import Testing

@testable import meetcap

/// Same structure and classes as a Slack 4.53 huddle window, with made-up names.
private func tile(_ name: String, id: String, speaking: Bool) -> [AXNode] {
    let mark = speaking ? " p-huddle_peer_tile__overlay--active_speaker" : ""
    return [
        AXNode(depth: 3, role: "AXCell", attributes: [
            "AXTitle": "View \(name)'s profile", "AXDOMIdentifier": "huddle-grid-gridcell-\(id)",
            "AXDOMClassList": "p-huddle_peer_tile",
        ]),
        AXNode(depth: 4, role: "AXButton", attributes: ["AXDOMClassList": "p-huddle_peer_tile__name_overlay" + mark]),
    ]
}

private func temporaryFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("speakers-\(UUID().uuidString).json")
}

private func speakers(_ url: URL) throws -> [String: [String: String]] {
    let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    return root?["speakers"] as? [String: [String: String]] ?? [:]
}

private let t0 = Date(timeIntervalSince1970: 1_000_000)

/// Highlights `names` from `start` to `end` seconds, sampled at 5 Hz.
private func highlight(_ namer: SpeakerNamer, _ names: [String], from start: Double, to end: Double) async {
    for t in stride(from: start, to: end, by: 0.2) {
        let tiles = ["Priya", "Marcus"].map { HuddleTile(name: $0, isSelf: false, speaking: names.contains($0)) }
            + [HuddleTile(name: "Dan", isSelf: true, speaking: true)]
        await namer.sample(at: t0.addingTimeInterval(t), tiles: tiles)
    }
}

private func segment(_ namer: SpeakerNamer, _ speaker: String, _ start: Double, _ end: Double) async {
    await namer.segment(speaker: speaker, start: t0.addingTimeInterval(start), end: t0.addingTimeInterval(end))
}

@Test func readsTiles() {
    let nodes = tile("Dan", id: "self_U1", speaking: false) + tile("Priya Shah", id: "U2", speaking: true)
        + tile("Marcus", id: "U3", speaking: false) + tile("Priya Shah", id: "U2", speaking: true)
    #expect(huddleTiles(in: nodes) == [
        HuddleTile(name: "Dan", isSelf: true, speaking: false),
        HuddleTile(name: "Priya Shah", isSelf: false, speaking: true),
        HuddleTile(name: "Marcus", isSelf: false, speaking: false),
    ])
}

/// Same structure as a Teams 26304 meeting window, with made-up names. `outline`: nil when muted, else whether it is lit.
private func teamsTile(_ title: String, label: String, outline: Bool?) -> [AXNode] {
    var nodes = [
        AXNode(depth: 3, role: "AXMenuItem", attributes: ["AXTitle": title + ", Context menu is available"]),
        AXNode(depth: 5, role: "AXStaticText", attributes: ["AXValue": label]),
    ]
    if let outline {
        nodes.append(AXNode(depth: 4, role: "AXGroup", attributes: [
            "AXDOMClassList": outline ? "fui-Flex vdi-frame-occlusion ___1vvhwjq" : "fui-Flex ___dv8x4j0",
        ]))
    }
    return nodes
}

@Test func readsTeamsTiles() {
    let me = AXNode(depth: 3, role: "AXImage", attributes: [
        "AXTitle": "Myself video, Dan Tanner, Unmuted, video is on, Fill frame, Has context menu",
    ])
    let nodes = [me] + teamsTile("Priya (Guest), video is on", label: "Priya (Guest)", outline: true)
        + teamsTile("Shah, Marcus, some new state", label: "Shah, Marcus", outline: false)
        + teamsTile("Lee, Ana, video is on, muted", label: "AL", outline: nil)
        + [AXNode(depth: 3, role: "AXMenuItem", attributes: ["AXTitle": "Leave"])]
    #expect(teamsTiles(in: nodes) == [
        HuddleTile(name: "Dan Tanner", isSelf: true, speaking: false),
        HuddleTile(name: "Priya", isSelf: false, speaking: true),
        HuddleTile(name: "Shah, Marcus", isSelf: false, speaking: false),
        HuddleTile(name: "Lee, Ana", isSelf: false, speaking: false),
    ])
    #expect(huddleTiles(in: nodes).isEmpty)
}

@Test func parsesProfileNames() {
    #expect(profileName("View Priya Shah's profile") == "Priya Shah")
    #expect(profileName("View James’ profile") == "James")
    #expect(profileName("More actions") == nil)
}

@Test func namesSpeakerAfterThreeVotes() async throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let namer = SpeakerNamer(file: SpeakersFile(url: url))
    for i in 0..<3 {
        #expect(try i == 0 || speakers(url).isEmpty)
        let start = Double(i) * 10
        await highlight(namer, ["Priya"], from: start, to: start + 4)
        await highlight(namer, ["Marcus"], from: start + 4, to: start + 8)
        await segment(namer, "Speaker 1", start, start + 4)
        await segment(namer, "Speaker 2", start + 4.2, start + 8)
    }
    #expect(try speakers(url) == [
        "Speaker 1": ["name": "Priya", "source": "auto"], "Speaker 2": ["name": "Marcus", "source": "auto"],
    ])
}

@Test func ambiguousOrMissingHighlightsDoNotVote() async throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let namer = SpeakerNamer(file: SpeakersFile(url: url))
    for i in 0..<5 {
        let start = Double(i) * 10
        await highlight(namer, ["Priya", "Marcus"], from: start, to: start + 4)  // crosstalk
        await highlight(namer, [], from: start + 4, to: start + 8)  // only Dan highlighted
        await segment(namer, "Speaker 1", start, start + 4)
        await segment(namer, "Speaker 2", start + 4, start + 8)
        await segment(namer, "Speaker 3", start + 8.5, start + 9.9)  // no samples
    }
    #expect(try speakers(url).isEmpty)
}

@Test func splitVotesNameNobody() async throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let namer = SpeakerNamer(file: SpeakersFile(url: url))
    for i in 0..<8 {
        let start = Double(i) * 5
        await highlight(namer, [i % 2 == 0 ? "Priya" : "Marcus"], from: start, to: start + 4)
        await segment(namer, "Speaker 1", start, start + 4)
    }
    #expect(try speakers(url).isEmpty)
}

@Test func manualNamesAndOtherKeysSurvive() throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let text = """
        {"note": "x", "speakers": {"Speaker 1": {"name": "Priya", "source": "manual"}, "Speaker 2": {"name": "Al", "source": "auto"}, "Speaker 4": "Zoe"}}
        """
    try Data(text.utf8).write(to: url)
    let changed = try SpeakersFile(url: url).update(
        participants: ["Marcus"], names: ["Speaker 1": "Marcus", "Speaker 2": "Marcus", "Speaker 4": "Marcus"])
    #expect(changed == ["Speaker 2": "Marcus"])
    let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let saved = try #require(root["speakers"] as? [String: Any])
    #expect(root["note"] as? String == "x")
    #expect((saved["Speaker 1"] as? [String: String])?["name"] == "Priya")
    #expect(saved["Speaker 4"] as? String == "Zoe")
}

@Test func halfWrittenFileIsLeftAlone() throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url) }
    try Data("{\"speakers\": {".utf8).write(to: url)
    #expect(throws: (any Error).self) { try SpeakersFile(url: url).update(participants: ["A"], names: [:]) }
    #expect(try String(contentsOf: url, encoding: .utf8) == "{\"speakers\": {")
}
