import Foundation
import Testing

@testable import meetcap

@Test func movesTheOldConfigFolder() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let old = base.appendingPathComponent("meeting-assistant"), new = base.appendingPathComponent("otto")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: old.appendingPathComponent("config.json"))

    Config.moveOldFolder(old, to: new)
    #expect(FileManager.default.fileExists(atPath: new.appendingPathComponent("config.json").path))
    #expect(!FileManager.default.fileExists(atPath: old.path))

    // A folder in the new place is never replaced.
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try Data("{\"old\": 1}".utf8).write(to: old.appendingPathComponent("config.json"))
    Config.moveOldFolder(old, to: new)
    #expect(try String(contentsOf: new.appendingPathComponent("config.json"), encoding: .utf8) == "{}")
}

@Test func movesALinkAsALink() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let target = base.appendingPathComponent("dotfiles"), old = base.appendingPathComponent("meeting-assistant")
    let new = base.appendingPathComponent("otto")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: old, withDestinationURL: target)

    Config.moveOldFolder(old, to: new)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: new.path) == target.path)
}

@Test func readsAliases() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(#"{"aliases": {"Ted": ["Ted Naleid", "Teddy"]}}"#.utf8).write(to: file)
    #expect(try Config.load(from: file).aliases == ["Ted": ["Ted Naleid", "Teddy"]])
    #expect(Config().aliases.isEmpty)
    #expect(Config().showMeetingWindow)
    try Data(#"{"showMeetingWindow": false}"#.utf8).write(to: file)
    #expect(try !Config.load(from: file).showMeetingWindow)
}

/// Settings files from version 0.8.2 may still name a canceller.
@Test func ignoresARemovedKey() throws {
    let config = try JSONDecoder().decode(Config.self, from: Data(#"{"echoCancellation": "webrtc", "micChannel": 2}"#.utf8))
    #expect(config.micChannel == 2)
}
