import Calls
import Foundation
import os
import UserNotifications

/// Decides when to ask whether a meeting that may have been forgotten should end. It only ever asks: nothing here
/// ends a meeting, because a quiet room or a finished call can still be a meeting.
struct ReminderRules {
    enum Reminder: Equatable {
        case callEnded
        case quiet(minutes: Int)
        case long(hours: Int)
    }

    /// A call app must hold the mic this long to count as a call, so opening its audio settings doesn't.
    static let minimumCall: TimeInterval = 30

    private let callEndedAfter: TimeInterval
    private let quietAfter: TimeInterval
    private let longAfter: TimeInterval
    private let start: Date

    private var lastLine: Date
    private var quietAsked = false
    private var micSince: Date?
    private var inCall = false
    /// The last sign of the call: the app holding the mic, or a call line. An app may release the mic on mute.
    private var lastCall: Date
    private var nextLong: Date

    init(config: Config, start: Date) {
        callEndedAfter = config.callEndedReminderMinutes * 60
        quietAfter = config.quietReminderMinutes * 60
        longAfter = config.longMeetingReminderHours * 3600
        self.start = start
        lastLine = start
        lastCall = start
        nextLong = start.addingTimeInterval(longAfter)
    }

    mutating func line(isCall: Bool, at time: Date) {
        lastLine = time
        quietAsked = false
        if isCall { lastCall = time }
    }

    /// Call every few seconds. Each call end and each quiet spell is asked about once, a long meeting every hour.
    /// When several are due at once, as after the Mac slept, they count as asked together.
    mutating func check(callAppHasMic: Bool, at now: Date) -> Reminder? {
        if callAppHasMic {
            let since = micSince ?? now
            micSince = since
            lastCall = now
            if now.timeIntervalSince(since) >= Self.minimumCall { inCall = true }
        } else {
            micSince = nil
        }

        var due: [Reminder] = []
        if callEndedAfter > 0, inCall, now.timeIntervalSince(lastCall) >= callEndedAfter {
            inCall = false
            due.append(.callEnded)
        }
        let quiet = now.timeIntervalSince(lastLine)
        if quietAfter > 0, !quietAsked, quiet >= quietAfter {
            quietAsked = true
            due.append(.quiet(minutes: Int(quiet / 60)))
        }
        if longAfter > 0, now >= nextLong {
            while nextLong <= now { nextLong += 3600 }
            due.append(.long(hours: Int(now.timeIntervalSince(start) / 3600)))
        }
        return due.first
    }
}

/// Shows the reminders as macOS notifications with End and Keep buttons. Everything is local; no Claude call.
@MainActor
final class ReminderRun: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let endAction = "end"
    /// One identifier, so a new reminder replaces the one before.
    private nonisolated static let request = "end-meeting"

    private nonisolated let rules: OSAllocatedUnfairLock<ReminderRules>
    private let callApps: [String]
    private var clock: Task<Void, Never>?
    private var onEnd: (@MainActor () -> Void)?

    /// Nil outside the app bundle, where macOS has no notifications to offer.
    init?(config: Config, callApps: [String]) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        rules = OSAllocatedUnfairLock(initialState: ReminderRules(config: config, start: Date()))
        self.callApps = callApps
        super.init()
    }

    nonisolated func line(_ line: WrittenLine) {
        rules.withLock { $0.line(isCall: line.source == .call, at: Date()) }
    }

    /// `onEnd` runs when the user picks End.
    func start(onEnd: @escaping @MainActor () -> Void) {
        self.onEnd = onEnd
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.request,
                actions: [
                    UNNotificationAction(identifier: Self.endAction, title: "End meeting"),
                    UNNotificationAction(identifier: "keep", title: "Keep recording"),
                ], intentIdentifiers: []),
        ])
        clock = Task { [rules, callApps] in
            do {
                if try await !center.requestAuthorization(options: [.alert, .sound]) {
                    report("[reminders: notifications are off; allow Otto in System Settings > Notifications]")
                }
            } catch {
                report("[reminders: \(error.localizedDescription)]")
            }
            while !Task.isCancelled {
                let hasMic = await Task.detached { !appsHoldingMic(callApps).isEmpty }.value
                if let reminder = rules.withLock({ $0.check(callAppHasMic: hasMic, at: Date()) }) { await show(reminder) }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stop() {
        clock?.cancel()
        onEnd = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.request])
    }

    private func show(_ reminder: ReminderRules.Reminder) async {
        let content = UNMutableNotificationContent()
        switch reminder {
        case .callEnded: content.title = "The call ended"
        case .quiet(let minutes): content.title = minutes == 1 ? "Quiet for 1 minute" : "Quiet for \(minutes) minutes"
        case .long(let hours): content.title = hours == 1 ? "Recording for 1 hour" : "Recording for \(hours) hours"
        }
        content.body = "Still recording. End the meeting?"
        content.sound = .default
        content.categoryIdentifier = Self.request
        do {
            try await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: Self.request, content: content, trigger: nil))
            report("  (reminder: \(content.title))")
        } catch {
            report("  (reminder not shown: \(content.title): \(error.localizedDescription))")
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    /// Only the End button ends the meeting; clicking or dismissing the notification keeps recording.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let end = response.actionIdentifier == Self.endAction
        completionHandler()
        guard end else { return }
        Task { @MainActor in self.onEnd?() }
    }
}
