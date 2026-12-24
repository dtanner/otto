// ABOUTME: Loads the speech models Otto needs, downloading what is missing, and checks them before the first meeting.
// ABOUTME: Only one Otto at a time downloads a model; the others wait for it.

import CoreML
import FluidAudio
import Foundation
import os

/// Each function returns a loaded model. FluidAudio downloads the files that are missing first.
struct SpeechModels: Sendable {
    let setup: SetupProgress
    /// Seconds to wait for another Otto that makes no progress, nil for as long as it takes. A meeting can't wait forever.
    var patience: TimeInterval?

    func voiceActivity() async throws -> VadManager {
        try await alone("voice-activity") { try await VadManager(progressHandler: setup.handler) }
    }

    func transcriber(_ version: AsrModelVersion = .v3) async throws -> AsrManager {
        try await alone("transcriber") {
            let manager = AsrManager(config: .default)
            try await manager.loadModels(try await AsrModels.downloadAndLoad(version: version, progressHandler: setup.handler))
            return manager
        }
    }

    func utterances(debounceMs: Int = ListenOptions().eouDebounceMs) async throws -> StreamingEouAsrManager {
        try await alone("utterances") {
            let manager = StreamingEouAsrManager(chunkSize: .ms160, eouDebounceMs: debounceMs)
            try await manager.loadModels(progressHandler: setup.handler)
            return manager
        }
    }

    /// `repairing`: a model that is there but doesn't load is downloaded again. FluidAudio does that itself for the others.
    func diarizer(repairing: Bool = false) async throws -> CallDiarizer {
        try await alone("diarizer", orFail: true) {
            do {
                return try await CallDiarizer(progressHandler: setup.handler)
            } catch where Self.isDamage(error) {
                ModelRecord.remove()
                guard repairing else { throw error }
                try? FileManager.default.removeItem(at: SetupProgress.modelsFolder.appendingPathComponent("nemotron-3-diarization"))
                return try await CallDiarizer(progressHandler: setup.handler)
            }
        }
    }

    /// Whether the files are at fault, and not the network.
    static func isDamage(_ error: any Error) -> Bool {
        if case Nemotron3Error.modelLoadFailed = error { return true }
        return (error as NSError).domain == MLModelErrorDomain
    }

    /// Once out of patience, `work` runs all the same, or not at all with `orFail`: FluidAudio deletes a diarizer that is
    /// only half there, which may be the other Otto's download. A meeting can do without that model, but not the others.
    private func alone<T: Sendable>(
        _ name: String, orFail: Bool = false, _ work: @Sendable () async throws -> T
    ) async throws -> T {
        let file = ModelRecord.folder.appendingPathComponent("\(name).lock")
        return try await withFileLock(
            file, patience: patience, progress: SetupProgress.folderSize, onWait: setup.waiting,
            onStuck: {
                if orFail { throw MeetcapError("another Otto that is getting it ready makes no progress") }
                setup.notWaiting()
            }, work)
    }
}

/// Runs `work` while no other process holds the lock on `file`. The system releases it when a process ends, however it does.
/// If `progress` stays the same for `patience` seconds, the other one may be stuck, and unless `onStuck` throws, `work` runs
/// without the lock.
func withFileLock<T: Sendable>(
    _ file: URL, patience: TimeInterval?, progress: @Sendable () -> Int64, onWait: @Sendable () -> Void,
    onStuck: @Sendable () throws -> Void = {}, _ work: @Sendable () async throws -> T
) async throws -> T {
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let descriptor = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
    // Without a lock, two downloads at once are possible, which is better than no meeting.
    guard descriptor >= 0 else { return try await work() }
    defer { close(descriptor) }
    var tries = 0, last = progress(), moved = Date()
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
        guard errno == EWOULDBLOCK || errno == EINTR else { break }
        tries += 1
        if tries == 4 { onWait() }
        if let patience, tries.isMultiple(of: 4) {
            let now = progress()
            if now != last { (last, moved) = (now, Date()) }
            if Date().timeIntervalSince(moved) >= patience {
                try onStuck()
                break
            }
        }
        try await Task.sleep(for: .milliseconds(250))
    }
    return try await work()
}

/// The model files as they were when every model last loaded. While they are unchanged, nothing has to be loaded to know
/// that this version of Otto has its models.
struct ModelRecord: Codable, Equatable {
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.dantanner.meetcap/models")
    private static let file = folder.appendingPathComponent("ready.json")
    static let modelNames = ["silero-vad", "parakeet-tdt-0.6b-v3", "parakeet-eou-streaming", "nemotron-3-diarization"]

    /// Of Otto: another version may need other models.
    var version: String
    /// Sizes by path in the models folder.
    var files: [String: Int]

    init(version: String, models: URL) {
        self.version = version
        files = [:]
        for name in Self.modelNames {
            let folder = models.appendingPathComponent(name)
            for path in FileManager.default.enumerator(atPath: folder.path)?.compactMap({ $0 as? String }) ?? [] {
                let values = try? folder.appendingPathComponent(path).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if values?.isRegularFile == true { files["\(name)/\(path)"] = values?.fileSize }
            }
        }
    }

    static func now() -> ModelRecord { ModelRecord(version: version, models: SetupProgress.modelsFolder) }

    static func saved() -> ModelRecord? {
        try? JSONDecoder().decode(ModelRecord.self, from: Data(contentsOf: file))
    }

    func save() { try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic) }
    static func remove() { try? FileManager.default.removeItem(at: file) }

    /// Whether this version of Otto downloaded a model again that then didn't load either, so the files are not at fault.
    static var repairFailed: Bool {
        get { (try? String(contentsOf: failedFile, encoding: .utf8)) == version }
        set {
            if newValue { try? version.write(to: failedFile, atomically: true, encoding: .utf8) } else {
                try? FileManager.default.removeItem(at: failedFile)
            }
        }
    }

    private static let failedFile = folder.appendingPathComponent("repair-failed")
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
}

/// Downloads the models that are missing and loads each once: that finds damaged files, and macOS prepares a new model the
/// first time it is loaded, which is slow. `quick` does nothing while the files are as they were after the last check, or if
/// this version already downloaded a model again in vain. `asLog` writes the progress as the log of a meeting has it.
func downloadModels(quick: Bool, asLog: Bool) async throws {
    if quick, ModelRecord.saved() == .now() { return }
    if quick, ModelRecord.repairFailed {
        throw MeetcapError("a speech model does not load, also after downloading it again. `otto download-models` tries once more")
    }
    let lines = ProgressLines(isTerminal: isatty(STDERR_FILENO) == 1)
    let setup = asLog ? SetupProgress() : SetupProgress(show: lines.show)
    let models = SpeechModels(setup: setup)
    if !quick { setup.checking() }
    ModelRecord.remove()
    do {
        _ = try await models.voiceActivity()
        _ = try await models.transcriber()
        _ = try await models.utterances()
        _ = try await models.diarizer(repairing: true)
    } catch {
        // Each model was downloaded again by now, by FluidAudio or above.
        if SpeechModels.isDamage(error) { ModelRecord.repairFailed = true }
        setup.finish()
        lines.end()
        throw MeetcapError("the speech models are not ready: \(error.localizedDescription)")
    }
    setup.finish()
    lines.end()
    ModelRecord.repairFailed = false
    ModelRecord.now().save()
    if !asLog { report("The speech models are ready.") }
}

/// Progress for a person. In a terminal the count overwrites itself; elsewhere, as in Homebrew's output, it shows each 100 MB.
final class ProgressLines: Sendable {
    private let isTerminal: Bool
    private let state = OSAllocatedUnfairLock(initialState: (isCounting: false, hundreds: 0, last: ""))

    init(isTerminal: Bool) { self.isTerminal = isTerminal }

    func show(_ text: String) {
        if let line = line(for: text) { FileHandle.standardError.write(Data(line.utf8)) }
    }

    /// Nil if there is nothing to show.
    func line(for text: String) -> String? {
        let count = text.hasPrefix("downloaded ") ? text.split(separator: " ").dropFirst().first.flatMap { Int($0) } : nil
        return state.withLock { state in
            guard let count else {
                // Each model that is waited for gives the same line.
                guard text != state.last else { return nil }
                state.last = text
                defer { state.isCounting = false }
                return (state.isCounting ? "\n" : "") + text + "\n"
            }
            if isTerminal {
                state.isCounting = true
                return "\r\u{1B}[K" + text
            }
            guard count / 100 > state.hundreds else { return nil }
            state.hundreds = count / 100
            return text + "\n"
        }
    }

    func end() {
        let isCounting = state.withLock { state in defer { state.isCounting = false }; return state.isCounting }
        if isCounting { FileHandle.standardError.write(Data("\n".utf8)) }
    }
}
