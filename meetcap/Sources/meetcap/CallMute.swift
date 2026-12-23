// ABOUTME: Follows the mute button of the call: while the user is muted there, the mic is replaced with silence.
// ABOUTME: When the button cannot be read, the mic counts as on, so nothing is lost without a sign.

import AppKit
import ApplicationServices
import Calls
import Foundation
import os

/// The mute button in a call app's windows. Its title says what a click does, so "Unmute" means muted now.
struct MuteButton: Sendable {
    let bundleID: String
    let titleWhenOn: String
    let titleWhenMuted: String

    /// Slack 4.53 in English. The button is in the huddle window, or in the main window while that one is closed.
    static let slack = MuteButton(
        bundleID: slackBundleID, titleWhenOn: "Mute microphone", titleWhenMuted: "Unmute microphone")

    /// Nil for another button.
    func isMuted(role: String, title: String) -> Bool? {
        guard role == kAXButtonRole else { return nil }
        return title == titleWhenMuted ? true : title == titleWhenOn ? false : nil
    }
}

/// When the user was muted, from the readings of the button.
struct MuteState {
    enum Reading {
        case muted, on
        /// In a call, but the button was not found.
        case unreadable
        /// No call in this app, or one in another app too, where the user may be heard.
        case noCall
    }

    /// The app redraws the button when its windows change, and a busy app answers late, so an unreadable one keeps its
    /// last state for this long.
    static let grace: TimeInterval = 10

    private(set) var isMuted = false
    /// Newest last. Audio is judged a moment after it was heard, so the last few changes are kept.
    private var changes: [(time: Date, isMuted: Bool)] = []
    private var lastRead = Date.distantPast

    /// Returns whether the state changed.
    mutating func update(_ reading: Reading, at now: Date) -> Bool {
        let was = isMuted
        // Unmuting happened somewhere since the last reading; taking the earliest keeps the first word after it.
        let since = min(lastRead, now)
        switch reading {
        case .muted, .on: (isMuted, lastRead) = (reading == .muted, now)
        case .noCall: isMuted = false
        case .unreadable: if now.timeIntervalSince(lastRead) >= Self.grace { isMuted = false }
        }
        guard isMuted != was else { return false }
        changes = changes.suffix(20) + [(isMuted || reading == .unreadable ? now : since, isMuted)]
        return true
    }

    func wasMuted(at time: Date) -> Bool {
        changes.last { $0.time <= time }?.isMuted ?? false
    }
}

/// Polls the mute button five times a second, and silences the mic while it says muted.
final class CallMute: Sendable {
    private let button: MuteButton
    private let callApps: [String]
    private let queue = DispatchQueue(label: "meetcap.mute")
    private let state = OSAllocatedUnfairLock(initialState: MuteState())
    private let isStopped = OSAllocatedUnfairLock(initialState: false)
    private let onMute = OSAllocatedUnfairLock<(@Sendable (Date) -> Void)?>(initialState: nil)

    // Accessed only on `queue`.
    private nonisolated(unsafe) var timer: DispatchSourceTimer?
    private nonisolated(unsafe) var found: AXUIElement?
    private nonisolated(unsafe) var nextSearch = Date.distantPast
    private nonisolated(unsafe) var searchPause = CallMute.shortestPause
    private nonisolated(unsafe) var inCall = false
    private nonisolated(unsafe) var nextCallCheck = Date.distantPast
    /// The running app, with whether its web accessibility tree was off before.
    private nonisolated(unsafe) var opened: (pid: pid_t, reader: AXReader, restoreManual: Bool)?

    private static let shortestPause: TimeInterval = 1
    private static let longestPause: TimeInterval = 15

    init(_ button: MuteButton, callApps: [String]) {
        (self.button, self.callApps) = (button, callApps)
    }

    var isMuted: Bool { state.withLock { $0.isMuted } }

    /// `action` gets the time of each mute.
    func whenMuted(_ action: @escaping @Sendable (Date) -> Void) { onMute.withLock { $0 = action } }

    func start() {
        queue.sync {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(20))
            timer.setEventHandler { [weak self] in self?.poll() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        isStopped.withLock { $0 = true }  // ends a search in progress
        queue.sync {
            timer?.cancel()
            timer = nil
            if let opened, opened.restoreManual { _ = opened.reader.setManualAccessibility(false) }
            (opened, found) = (nil, nil)
        }
    }

    /// The mic, silent while muted. Silence rather than no audio keeps later speech at its time, and ends an open line.
    func silencing(_ frames: AsyncStream<AudioFrame>) -> AsyncStream<AudioFrame> {
        let (out, continuation) = AsyncStream.makeStream(of: AudioFrame.self, bufferingPolicy: .unbounded)
        let task = Task {
            for await frame in frames {
                continuation.yield(state.withLock { $0.wasMuted(at: frame.arrival) } ? frame.silenced : frame)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return out
    }

    private func poll() {
        let reading = read()
        let now = Date()
        guard state.withLock({ $0.update(reading, at: now) }) else { return }
        if isMuted {
            report("[mic: muted in the call, so not transcribed]")
            onMute.withLock { $0 }?(now)
        } else {
            report("[mic: \(reading == .on ? "no longer muted" : "the mute button is gone, so it counts as on")]")
        }
    }

    private func read() -> MuteState.Reading {
        let now = Date()
        if now >= nextCallCheck {
            inCall = appsHoldingMic(callApps) == [button.bundleID]
            nextCallCheck = now.addingTimeInterval(1)
        }
        guard inCall else {
            (found, nextSearch, searchPause) = (nil, now, Self.shortestPause)
            return .noCall
        }
        if let found {
            if let muted = isMuted(found) { return muted ? .muted : .on }
            (self.found, nextSearch, searchPause) = (nil, now, Self.shortestPause)  // redrawn
        }
        // A search reads the app's windows in full, so it runs less and less often while it finds nothing.
        guard now >= nextSearch, AXIsProcessTrusted() else { return .unreadable }
        found = search()
        nextSearch = Date().addingTimeInterval(searchPause)
        searchPause = min(2 * searchPause, Self.longestPause)
        return found.flatMap(isMuted).map { $0 ? .muted : .on } ?? .unreadable
    }

    private func search() -> AXUIElement? {
        guard let reader = reader() else { return nil }
        for window in reader.windows() {
            let element = reader.first(under: window, isCancelled: { isStopped.withLock { $0 } }, where: {
                button.isMuted(role: $0.role, title: $0.title) != nil
            })
            if let element { return element }
        }
        return nil
    }

    private func isMuted(_ element: AXUIElement) -> Bool? {
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return button.isMuted(role: kAXButtonRole, title: title as? String ?? "")
    }

    private func reader() -> AXReader? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: button.bundleID).first else { return nil }
        let pid = app.processIdentifier
        let known = opened.flatMap { $0.pid == pid ? $0 : nil }
        let reader = known?.reader ?? AXReader(pid: pid)
        // Before every search: another reader that ends, such as `meetcap huddle`, turns the tree off.
        let wasOn = reader.setManualAccessibility(true)
        opened = (pid, reader, known?.restoreManual ?? !wasOn)
        return reader
    }
}

extension AudioFrame {
    var silenced: AudioFrame {
        AudioFrame(samples: [Float](repeating: 0, count: samples.count), arrival: arrival, time: time)
    }
}
