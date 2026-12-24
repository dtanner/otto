// ABOUTME: Tests of the check that the speech models are there: the record of files, the lock and the progress lines.
// ABOUTME: No model is downloaded or loaded.

import CoreML
import FluidAudio
import Foundation
import os
import Testing
@testable import meetcap

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Test func recordChangesWithTheModelFilesAndTheVersion() throws {
    let models = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: models) }
    let bundle = models.appendingPathComponent("silero-vad/a.mlmodelc"), weights = bundle.appendingPathComponent("weight.bin")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    try Data(count: 10).write(to: weights)
    let record = ModelRecord(version: "1", models: models)
    #expect(record.files == ["silero-vad/a.mlmodelc/weight.bin": 10])
    #expect(record != ModelRecord(version: "2", models: models))
    // Another app's model.
    try FileManager.default.createDirectory(at: models.appendingPathComponent("other"), withIntermediateDirectories: true)
    try Data(count: 10).write(to: models.appendingPathComponent("other/weight.bin"))
    #expect(record == ModelRecord(version: "1", models: models))
    try Data(count: 9).write(to: weights)
    #expect(record != ModelRecord(version: "1", models: models))
}

@Test func onlyOneHoldsTheLock() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("a.lock"), waits = OSAllocatedUnfairLock(initialState: 0)
    let inside = OSAllocatedUnfairLock(initialState: 0)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<2 {
            group.addTask {
                try await withFileLock(file, patience: 60, progress: { 0 }, onWait: { waits.withLock { $0 += 1 } }, onStuck: {}, {
                    #expect(inside.withLock { $0 += 1; return $0 } == 1)
                    try await Task.sleep(for: .milliseconds(1500))
                    inside.withLock { $0 -= 1 }
                })
            }
        }
        try await group.waitForAll()
    }
    #expect(waits.withLock { $0 } == 1)
}

@Test func aStuckHolderOfTheLockIsNotWaitedFor() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("a.lock"), holder = open(file.path, O_CREAT | O_RDWR, 0o644)
    defer { close(holder) }
    #expect(flock(holder, LOCK_EX) == 0)
    let start = Date()
    #expect(try await withFileLock(file, patience: 1, progress: { 0 }, onWait: {}, onStuck: { 8 }, { 7 }) == 8)
    #expect(Date().timeIntervalSince(start) >= 1)
    await #expect(throws: MeetcapError.self) {
        try await withFileLock(file, patience: 1, progress: { 0 }, onWait: {}, onStuck: { throw MeetcapError("stuck") }, { 7 })
    }
    // The holder makes progress for a while.
    let size = OSAllocatedUnfairLock(initialState: Int64(0)), again = Date()
    let growing: @Sendable () -> Int64 = { size.withLock { $0 = min($0 + 1, 3); return $0 } }
    #expect(try await withFileLock(file, patience: 1, progress: growing, onWait: {}, onStuck: { 8 }, { 7 }) == 8)
    #expect(Date().timeIntervalSince(again) >= 2.5)
}

@Test func nothingIsReportedAfterTheSetup() {
    let shown = OSAllocatedUnfairLock(initialState: 0)
    let setup = SetupProgress { _ in shown.withLock { $0 += 1 } }
    setup.finish()
    setup.waiting()
    #expect(shown.withLock { $0 } == 0)
}

@Test func onlyABadModelIsDownloadedAgain() {
    #expect(SpeechModels.isDamage(Nemotron3Error.modelLoadFailed("no weights")))
    #expect(SpeechModels.isDamage(AsrModelsError.loadingFailed("Vocabulary parsing failed")))
    #expect(SpeechModels.isDamage(NSError(domain: MLModelErrorDomain, code: 3)))
    #expect(!SpeechModels.isDamage(URLError(.notConnectedToInternet)))
    #expect(!SpeechModels.isDamage(DownloadError.invalidResponse))
    #expect(!SpeechModels.isDamage(CancellationError()))
}

@Test func progressOverwritesItselfInATerminal() {
    let lines = ProgressLines(isTerminal: true)
    #expect(lines.line(for: "downloading speech models") == "downloading speech models\n")
    #expect(lines.line(for: "downloaded 1 MB") == "\r\u{1B}[Kdownloaded 1 MB")
    #expect(lines.line(for: "compiling") == "\ncompiling\n")
    #expect(lines.line(for: "compiling") == nil)
}

@Test func progressIsShortElsewhere() {
    let lines = ProgressLines(isTerminal: false)
    #expect((1...250).compactMap { lines.line(for: "downloaded \($0) MB") } == ["downloaded 100 MB\n", "downloaded 200 MB\n"])
    #expect(lines.line(for: "compiling") == "compiling\n")
}
