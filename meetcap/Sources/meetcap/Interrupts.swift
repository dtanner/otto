// ABOUTME: Handles Ctrl-C and SIGTERM, so a recording can finish its last lines before the program ends.
// ABOUTME: What a signal does can change: it ends a start at once, and a running meeting in order.

import Foundation

/// Runs `action` on Ctrl-C and SIGTERM instead of ending the program.
@MainActor
final class Interrupts {
    var action: (Int32) -> Void
    private var sources: [DispatchSourceSignal] = []

    init(_ action: @escaping (Int32) -> Void) {
        self.action = action
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.action(number) } }
            source.resume()
            sources.append(source)
        }
    }

    func stop() { sources.forEach { $0.cancel() } }
}
