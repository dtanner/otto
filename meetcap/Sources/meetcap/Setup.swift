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
        /// A download that goes on after this, for a later meeting, is not reported.
        var finished = false
        /// The folder size when the current model's download began, or nil once its compile was reported.
        var modelStart: Int64?
        var shownMB = 0
        var ticker: Task<Void, Never>?
    }

    private let show: @Sendable (String) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let baseline = SetupProgress.folderSize()

    init(show: @escaping @Sendable (String) -> Void = { report("[setup] \($0)") }) { self.show = show }

    /// For every FluidAudio loader's `progressHandler`.
    var handler: ProgressHandler {
        { [self] progress in update(progress.phase) }
    }

    private func update(_ phase: DownloadPhase) {
        guard !state.withLock({ $0.finished }) else { return }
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
            show("downloading speech models, about 1 GB on a first run. This takes a few minutes")
            startCounting()
        case .compiling(let name) where !name.isEmpty:
            // Loading compiles every time, in well under a second; only the first load after a large download is slow.
            guard let start = state.withLock({ state in defer { state.modelStart = nil }; return state.modelStart })
            else { return }
            if Self.folderSize() - start > 20_000_000 { show("compiling the speech models") }
        default:
            break
        }
    }

    /// Another Otto is downloading or loading a model that this one needs too.
    func waiting() {
        guard !state.withLock({ $0.finished }) else { return }
        // For each model, which also tells `meetcap-app.sh start` that the start goes on.
        show("waiting for another Otto that is getting the speech models ready")
        startCounting()
    }

    func notWaiting() { show("the other Otto makes no progress; going on without it") }
    func checking() { show("checking the speech models, which can take a minute") }

    private func startCounting() {
        let ticker = Task.detached { [self] in
            while !Task.isCancelled {
                tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        state.withLock { state in
            state.ticker?.cancel()
            state.ticker = ticker
            if state.finished { ticker.cancel() }
        }
    }

    private func tick() {
        let mb = Int(max(0, Self.folderSize() - baseline) / 1_000_000)
        let changed = state.withLock { state in
            defer { state.shownMB = mb }
            return mb != state.shownMB
        }
        if changed { show("downloaded \(mb) MB") }
    }

    /// Call once every model is loaded, or is no longer waited for.
    func finish() {
        state.withLock { state in
            state.finished = true
            state.ticker?.cancel()
        }
    }

    static func folderSize() -> Int64 {
        guard let files = FileManager.default.enumerator(at: modelsFolder, includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}

/// The result of `work`, or nil when it takes longer than `limit`. The work itself goes on.
func waiting<T: Sendable>(
    atMost limit: Duration, for work: @escaping @Sendable () async throws -> T
) async throws -> T? {
    let (results, feed) = AsyncStream.makeStream(of: Result<T, any Error>?.self)
    Task { feed.yield(await Task { try await work() }.result) }
    let timer = Task {
        try await Task.sleep(for: limit)
        feed.yield(nil)
    }
    defer { timer.cancel() }
    for await result in results { return try result?.get() }
    return nil
}
