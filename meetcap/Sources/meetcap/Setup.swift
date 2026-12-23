import FluidAudio
import Foundation
import os

/// Reports model downloads as "[setup] ..." lines on stderr, which `meetcap-app.sh start` shows in the terminal while it
/// waits. A first run downloads about 1 GB, which takes minutes; without these lines the start looks hung.
///
/// FluidAudio reports a fraction per model file set, and one model can take several sets, so the amount is the growth
/// of the models folder instead.
final class SetupProgress: Sendable {
    static let modelsFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FluidAudio/Models")

    private struct State {
        var downloading = false
        /// The folder size when the current model's download began, or nil once its compile was reported.
        var modelStart: Int64?
        var shownMB = 0
        var ticker: Task<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let baseline = SetupProgress.folderSize()

    /// For every FluidAudio loader's `progressHandler`.
    var handler: ProgressHandler {
        { [self] progress in update(progress.phase) }
    }

    private func update(_ phase: DownloadPhase) {
        switch phase {
        case .downloading(_, let totalFiles) where totalFiles > 0:
            let (first, newModel) = state.withLock { state in
                defer { state.downloading = true }
                return (!state.downloading, state.modelStart == nil)
            }
            if newModel {
                let size = Self.folderSize()
                state.withLock { $0.modelStart = $0.modelStart ?? size }
            }
            guard first else { return }
            report("[setup] downloading speech models, about 1 GB on a first run. This takes a few minutes")
            let ticker = Task.detached { [self] in
                while !Task.isCancelled {
                    tick()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            state.withLock { $0.ticker = ticker }
        case .compiling(let name) where !name.isEmpty:
            // Loading compiles every time, in well under a second; only the first load after a large download is slow.
            guard let start = state.withLock({ state in defer { state.modelStart = nil }; return state.modelStart })
            else { return }
            if Self.folderSize() - start > 20_000_000 { report("[setup] compiling the speech models") }
        default:
            break
        }
    }

    private func tick() {
        let mb = Int(max(0, Self.folderSize() - baseline) / 1_000_000)
        let changed = state.withLock { state in
            defer { state.shownMB = mb }
            return mb != state.shownMB
        }
        if changed { report("[setup] downloaded \(mb) MB") }
    }

    /// Call once every model is loaded.
    func finish() {
        state.withLock { $0.ticker }?.cancel()
    }

    /// Gives up on a download that hangs: when the models folder has not grown for `limit`. `meetcap-app.sh start`
    /// stops a capture that shows no progress for 2 minutes, so the limit is shorter.
    static func unlessStalled<T: Sendable>(
        limit: Duration = .seconds(90), _ load: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let task = Task { try await load() }
        let watch = Task {
            var size = folderSize()
            var grew = ContinuousClock.now
            while ContinuousClock.now - grew < limit {
                try await Task.sleep(for: .seconds(1))
                let now = folderSize()
                if now != size { (size, grew) = (now, .now) }
            }
            task.cancel()
        }
        defer { watch.cancel() }
        do {
            return try await task.value
        } catch where task.isCancelled {
            throw MeetcapError("no progress for \(limit)")
        }
    }

    private static func folderSize() -> Int64 {
        guard let files = FileManager.default.enumerator(at: modelsFolder, includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}
