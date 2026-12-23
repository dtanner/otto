// ABOUTME: Automatic call recording: while it is on, watches the call apps and has `otto` record the calls.
// ABOUTME: What it can't record it says in a notification and in the menu, never in a dialog that takes over a call.

import AppKit
import ApplicationServices
import Calls
import UserNotifications

@MainActor
final class CallRecorder {
    /// Test meetings have a setting of their own, or a local build would record the same call as the installed app.
    private static let key = "recordCalls" + (ProcessInfo.processInfo.environment["MEET_ROOT"] ?? "")
    private var watch: Task<Void, Never>?
    /// Why the last call was not recorded, or not to its end.
    private var problem: String?

    var isOn: Bool { UserDefaults.standard.bool(forKey: Self.key) }

    /// The line under the menu item.
    var note: String? {
        guard isOn else { return nil }
        return AXIsProcessTrusted() ? problem : "Allow Otto Menu under Accessibility in System Settings"
    }

    func toggle() {
        UserDefaults.standard.set(!isOn, forKey: Self.key)
        guard isOn else {
            // A meeting being recorded goes on until its call ends.
            watch?.cancel()
            (watch, problem) = (nil, nil)
            return
        }
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        start()
    }

    func start() {
        guard isOn, watch == nil else { return }
        watch = Task { [weak self] in
            var apps = StartMeeting.callApps()
            var watcher = CallWatcher(apps: apps)
            var rules = CallRules()
            while !Task.isCancelled {
                let reading = await watcher.read()
                guard let self, !Task.isCancelled else { return }
                switch rules.check(reading, active: Self.active(), at: Date()) {
                case .record(let call): self.record(call)
                case .notRecognized(let apps): self.report(Self.unrecognized(apps))
                case nil: break
                }
                // meetcap reads the config file for each meeting, so this follows it too, between calls.
                if reading.apps.isEmpty, case let current = StartMeeting.callApps(), current != apps {
                    (apps, watcher) = (current, CallWatcher(apps: current))
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private static func active() -> CallRules.Active {
        guard let recording = StartMeeting.recording() else { return .none }
        let stopping = recording.folder.appendingPathComponent(".stopping")
        return FileManager.default.fileExists(atPath: stopping.path) ? .ending : .going
    }

    /// `otto record` runs until the call ends, so what it reports may come much later.
    private func record(_ call: Call) {
        problem = nil
        StartMeeting.run(["record", "--name=\(call.name)", "--", call.title]) { [weak self] problem in
            // The user may have started a meeting at the same moment.
            guard let problem, StartMeeting.recording() == nil else { return }
            self?.report(problem)
        }
    }

    private static func unrecognized(_ apps: Set<String>) -> String {
        guard AXIsProcessTrusted() else {
            return "To record calls, allow Otto Menu in System Settings > Privacy & Security > Accessibility."
        }
        let names = apps.map { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName ?? id
        }
        return "\(names.sorted().joined(separator: " and ")) is using the mic, but Otto found no call window. "
            + "If this is a call, start a meeting from the menu bar."
    }

    private func report(_ text: String) {
        problem = text
        let content = UNMutableNotificationContent()
        content.title = "Not recording"
        content.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "call", content: content, trigger: nil))
    }
}
