// ABOUTME: Gets the speech models ready when the menu bar app opens, so that the first meeting doesn't wait for them.
// ABOUTME: Runs `meetcap download-models` and keeps what the menu says about it.

import Foundation

@MainActor
final class ModelCheck {
    enum State: Equatable {
        /// Also while checking, which takes a moment and needs no words.
        case ready
        case working(String)
        case failed(String)
    }

    private(set) var state = State.ready { didSet { if state != oldValue { onChange() } } }
    var onChange: () -> Void = {}
    private var isRunning = false

    private static let meetcap = StartMeeting.meet.deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("MacOS/meetcap")

    /// `again`: the user asked for it, so also if a model did not load before.
    func start(again: Bool = false) {
        guard !isRunning else { return }
        isRunning = true
        state = .ready
        let process = Process()
        process.executableURL = Self.meetcap
        process.arguments = ["download-models", "--log"] + (again ? [] : ["--quick"])
        let output = Pipe()
        process.standardError = output
        do {
            try process.run()
        } catch {
            isRunning = false
            state = .failed(error.localizedDescription)
            return
        }
        Task {
            var last = ""
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    if let text = Self.progress(in: line) { state = .working(text) } else { last = line }
                }
            } catch {}
            // The pipe closes when the process ends, so this doesn't hold up the app.
            process.waitUntilExit()
            isRunning = false
            state = process.terminationStatus == 0 ? .ready : .failed(Self.problem(in: last))
        }
    }

    static func progress(in line: String) -> String? {
        let mark = "[setup] "
        guard line.hasPrefix(mark) else { return nil }
        let text = line.dropFirst(mark.count)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    static func problem(in line: String) -> String {
        line.isEmpty ? "The download stopped. See `otto download-models`." : String(line.trimmingPrefix("error: "))
    }
}
