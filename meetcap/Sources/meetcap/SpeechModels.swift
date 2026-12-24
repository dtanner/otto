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
    /// Downloads a model again that is there but doesn't load. FluidAudio does that itself for most files.
    var repairs = false

    func voiceActivity() async throws -> VadManager {
        try await alone("voice-activity") { try await VadManager(progressHandler: setup.handler) }
    }

    func transcriber(_ version: AsrModelVersion = .v3) async throws -> AsrManager {
        try await alone("transcriber") {
            let manager = AsrManager(config: .default)
            let load = { try await AsrModels.downloadAndLoad(version: version, progressHandler: setup.handler) }
            do {
                try await manager.loadModels(try await load())
            } catch where repairs && Self.isDamage(error) {
                let vocabulary = "parakeet-tdt-0.6b-v3/\(ModelNames.ASR.vocabularyFile)"
                try? FileManager.default.removeItem(at: SetupProgress.modelsFolder.appendingPathComponent(vocabulary))
                try await manager.loadModels(try await load())
            }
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

    func diarizer() async throws -> CallDiarizer {
        let folder = SetupProgress.modelsFolder.appendingPathComponent("nemotron-3-diarization")
        // FluidAudio writes this file last, and deletes the folder if it is missing or of another version.
        let mark = folder.appendingPathComponent(ModelNames.Nemotron3.weightsVersionFile)
        let isComplete: @Sendable () -> Bool = {
            let version = try? String(contentsOf: mark, encoding: .utf8)
            return version?.trimmingCharacters(in: .whitespacesAndNewlines) == ModelNames.Nemotron3.weightsVersion
        }
        return try await alone("diarizer", isComplete: isComplete) {
            do {
                return try await CallDiarizer(progressHandler: setup.handler)
            } catch where repairs && Self.isDamage(error) {
                try? FileManager.default.removeItem(at: folder)
                return try await CallDiarizer(progressHandler: setup.handler)
            }
        }
    }

    /// Whether the files are at fault, and not the network.
    static func isDamage(_ error: any Error) -> Bool {
        if case Nemotron3Error.modelLoadFailed = error { return true }
        if case AsrModelsError.loadingFailed = error { return true }
        return (error as NSError).domain == MLModelErrorDomain
    }

    /// Once out of patience, a model that is complete is loaded all the same, but nothing is downloaded or deleted: the other
    /// Otto may be at it.
    private func alone<T: Sendable>(
        _ name: String, isComplete: @Sendable () -> Bool = { true }, _ work: @Sendable () async throws -> T
    ) async throws -> T {
        let file = ModelRecord.folder.appendingPathComponent("\(name).lock")
        do {
            return try await withFileLock(
                file, patience: patience, progress: SetupProgress.folderSize, onWait: setup.waiting,
                onStuck: {
                    setup.notWaiting()
                    let problem = MeetcapError("another Otto is downloading the \(name) model and makes no progress")
                    guard isComplete() else { throw problem }
                    ModelHub.offlineMode = true
                    defer { ModelHub.offlineMode = false }
                    do { return try await work() } catch is DownloadError { throw problem }
                }, work)
        } catch where Self.isDamage(error) {
            // So that the next check loads the models, although the sizes of the files are right.
            ModelRecord.remove()
            throw error
        }
    }
}

/// Runs `work` while no other process holds the lock on `file`. The system releases it when a process ends, however it does.
/// If `progress` stays the same for `patience` seconds, the other one may be stuck, and `onStuck` runs instead, without the lock.
func withFileLock<T: Sendable>(
    _ file: URL, patience: TimeInterval?, progress: @Sendable () -> Int64, onWait: @Sendable () -> Void,
    onStuck: @Sendable () async throws -> T, _ work: @Sendable () async throws -> T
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
            if Date().timeIntervalSince(moved) >= patience { return try await onStuck() }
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
    let models = SpeechModels(setup: setup, repairs: true)
    if !quick { setup.checking() }
    ModelRecord.remove()
    do {
        _ = try await models.voiceActivity()
        _ = try await models.transcriber()
        _ = try await models.utterances()
        _ = try await models.diarizer()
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
