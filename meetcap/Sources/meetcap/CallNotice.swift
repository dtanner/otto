// ABOUTME: Tells the others in a call that Otto is transcribing it: when to, how often to try, and when to give up.
// ABOUTME: It informs people and never waits for them; transcription goes on whether or not the notice was posted.

import Calls
import Foundation
import UserNotifications

/// Decides when to post the notice of a meeting, once, and when to ask the user to tell the others instead.
struct NoticeRules {
    enum Seen: Equatable {
        /// No call window that can be read.
        case nothing
        case alone
        case others(canPost: Bool)
    }

    enum Step: Equatable {
        case none, post, askUser
    }

    /// How long a call may go on without a window to read before the user is asked.
    static let patience: TimeInterval = 60
    /// Between tries, for a message box in use or a Slack that is busy.
    static let pauses: [TimeInterval] = [5, 10, 20]

    private(set) var isSent = false
    private var hasAsked = false
    private var unseenSince: Date?
    private var tries = 0
    private var nextTry = Date.distantPast

    mutating func next(_ seen: Seen, inCall: Bool, at now: Date) -> Step {
        guard !isSent else { return .none }
        if seen != .nothing || !inCall { unseenSince = nil }
        switch seen {
        case .alone: return .none
        case .nothing:
            guard inCall else { return .none }
            let since = unseenSince ?? now
            unseenSince = since
            return now.timeIntervalSince(since) >= Self.patience ? askUser() : .none
        case .others(canPost: false): return askUser()
        case .others(canPost: true):
            if tries > Self.pauses.count { return askUser() }
            return now >= nextTry ? .post : .none
        }
    }

    mutating func tried(_ result: HuddleThread.Result, at now: Date) {
        switch result {
        case .sent: isSent = true
        case .unclear: tries = Self.pauses.count + 1  // another try could post it twice
        case .inUse, .notTaken:
            if tries < Self.pauses.count { nextTry = now.addingTimeInterval(Self.pauses[tries]) }
            tries += 1
        }
    }

    private mutating func askUser() -> Step {
        defer { hasAsked = true }
        return hasAsked ? .none : .askUser
    }
}

/// Watches the call window for others, and posts the notice in a Slack huddle's thread.
final class CallNotice: @unchecked Sendable {
    /// notice.json in the meeting's folder, which the meeting window reads. Without the file nobody else was seen.
    private struct Record: Encodable {
        var told: Bool
    }

    private let settings: @Sendable () -> Config?
    private let callApps: [String]
    private let evenAlone: Bool
    private let file: URL
    private let queue = DispatchQueue(label: "meetcap.notice")

    // Accessed only on `queue`.
    private var timer: DispatchSourceTimer?
    private let huddle = HuddleWindow()
    private var rules = NoticeRules()
    private var config: Config
    private var told: Bool?

    /// `settings` reads the config file again, since the user may answer whether to send the notice during the meeting.
    /// `evenAlone` posts with nobody else in the call, to test it.
    init(config: Config, callApps: [String], folder: URL, evenAlone: Bool, settings: @escaping @Sendable () -> Config?) {
        (self.config, self.callApps, self.evenAlone, self.settings) = (config, callApps, evenAlone, settings)
        file = folder.appendingPathComponent("notice.json")
    }

    func start() {
        queue.sync {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .seconds(2), leeway: .milliseconds(200))
            timer.setEventHandler { [weak self] in self?.poll() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Says in the call that transcription is off, if the call goes on and was told that it was on.
    func stop() {
        queue.async { [self] in
            guard timer != nil else { return }
            timer?.cancel()
            timer = nil
            if rules.isSent, !appsHoldingMic(callApps).isEmpty { sayItIsOff() }
            huddle.close()
        }
    }

    /// Returns once `stop` is done.
    func stopped() async {
        await withCheckedContinuation { done in queue.async { done.resume() } }
    }

    private func poll() {
        guard !rules.isSent else { return }
        config = settings() ?? config
        guard config.callNotice != false, let seen = look() else { return }
        if case .others = seen { record(told: false) }
        // Nil while the menu bar app is asking the user whether to send it.
        guard config.callNotice == true else { return }
        // `HuddleWindow` reads only Slack and Teams; a call in another app has no window to find, so the user is asked.
        switch rules.next(seen, inCall: !appsHoldingMic(callApps).isEmpty, at: Date()) {
        case .none: break
        case .askUser:
            record(told: false)
            askUser()
        case .post:
            let result = post(config.callNoticeText, within: 15)
            rules.tried(result, at: Date())
            report("[notice: \(result == .sent ? "posted in the huddle's thread" : "not posted (\(result))")]")
            if rules.isSent { record(told: true) }
        }
    }

    /// Nil while the window redraws.
    private func look() -> NoticeRules.Seen? {
        guard let tiles = huddle.tiles() else { return .nothing }
        if tiles.isEmpty { return nil }
        return evenAlone || tiles.contains { !$0.isSelf } ? .others(canPost: huddle.bundleID == slackBundleID) : .alone
    }

    private func post(_ text: String, within seconds: TimeInterval) -> HuddleThread.Result {
        guard let (window, reader) = huddle.open else { return .notTaken }
        return HuddleThread(window: window, reader: reader, deadline: Date().addingTimeInterval(seconds)).post(text)
    }

    /// `otto stop` waits 10 s for the recording to end, so this takes less.
    private func sayItIsOff() {
        huddle.wake()  // the reader of the speaker names may have turned Slack's tree off
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            if look() == .others(canPost: true) {
                report("[notice: end \(post(noticeOfEnd, within: 4) == .sent ? "posted" : "not posted")]")
                return
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    private func record(told: Bool) {
        guard told != self.told else { return }
        self.told = told
        do {
            try JSONEncoder().encode(Record(told: told)).write(to: file, options: .atomic)
        } catch {
            report("[notice: notice.json not written: \(error.localizedDescription)]")
        }
    }

    private func askUser() {
        report("[notice: could not be posted, so the user is asked to tell the others]")
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            let content = UNMutableNotificationContent()
            content.title = "Tell the others that Otto is transcribing"
            content.body = "Otto could not post it in this call, so please say it out loud."
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "notice", content: content, trigger: nil))
        }
    }
}
