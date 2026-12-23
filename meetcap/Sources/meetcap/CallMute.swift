// ABOUTME: Follows the mute button of the call: while the user is muted there, the mic is replaced with silence.
// ABOUTME: When the button cannot be read, the mic counts as on, so nothing is lost without a sign.

import ApplicationServices
import AppKit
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

/// Whether the mic counts as muted, from the readings of the button.
struct MuteState {
    /// The app redraws the button when its windows change, so an unreadable one keeps its last state for this long.
    static let grace: TimeInterval = 2

    private(set) var isMuted = false
    private var lastRead = Date.distantPast

    /// `reading` is nil when the button was not found. Returns whether the state changed.
    mutating func update(_ reading: Bool?, at now: Date) -> Bool {
        let was = isMuted
        if let reading {
            (isMuted, lastRead) = (reading, now)
        } else if now.timeIntervalSince(lastRead) >= Self.grace {
            isMuted = false
        }
        return isMuted != was
    }
}

/// Polls the mute button five times a second, and silences the mic while it says muted.
final class CallMute: Sendable {
    private let button: MuteButton
    private let queue = DispatchQueue(label: "meetcap.mute")
    private let state = OSAllocatedUnfairLock(initialState: MuteState())

    // Accessed only on `queue`.
    private nonisolated(unsafe) var timer: DispatchSourceTimer?
    private nonisolated(unsafe) var found: AXUIElement?
    private nonisolated(unsafe) var nextSearch = Date.distantPast
    /// The running app, with whether its web accessibility tree was off before.
    private nonisolated(unsafe) var opened: (pid: pid_t, reader: AXReader, restoreManual: Bool)?

    init(_ button: MuteButton) {
        self.button = button
    }

    var isMuted: Bool { state.withLock { $0.isMuted } }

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
            for await frame in frames { continuation.yield(isMuted ? frame.silenced : frame) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return out
    }

    private func poll() {
        let now = Date()
        let reading = read(at: now)
        guard state.withLock({ $0.update(reading, at: now) }) else { return }
        report(isMuted ? "[mic: muted in the call, so not transcribed]" : "[mic: no longer muted]")
    }

    private func read(at now: Date) -> Bool? {
        if let found {
            if let muted = isMuted(found) { return muted }
            (self.found, nextSearch) = (nil, now)  // redrawn, or the call ended
        }
        // A search reads the app's windows in full, so it runs once a second, and only during a call.
        guard now >= nextSearch else { return nil }
        nextSearch = now.addingTimeInterval(1)
        guard AXIsProcessTrusted(), !appsHoldingMic([button.bundleID]).isEmpty, let reader = reader() else { return nil }
        for window in reader.windows() {
            if let element = reader.first(under: window, where: { button.isMuted(role: $0.role, title: $0.title) != nil }) {
                found = element
                return isMuted(element)
            }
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
        if let opened, opened.pid == pid { return opened.reader }
        let reader = AXReader(pid: pid)
        let wasOn = reader.setManualAccessibility(true)
        opened = (pid, reader, !wasOn)
        return reader
    }
}

extension AudioFrame {
    var silenced: AudioFrame {
        AudioFrame(samples: [Float](repeating: 0, count: samples.count), arrival: arrival, time: time)
    }
}
