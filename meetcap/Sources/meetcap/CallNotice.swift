// ABOUTME: Tells the others in a call that Otto is transcribing it: when to, how often to try, and when to give up.
// ABOUTME: It informs people and never waits for them; transcription goes on whether or not the notice was posted.

import Calls
import Foundation
import os
import UserNotifications

/// Decides when to post the notice in a call, once, and when to ask the user to tell the others instead.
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
        case .sent, .unwanted: isSent = true  // unwanted: this huddle was told before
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

/// Notices when the user went from one call to another while the meeting goes on.
struct CallChange {
    private var hold = MicHold()
    private var wasInCall = false
    private var title: String?

    /// `title` is nil when no window tells it, which is no change.
    mutating func update(inCall: Bool, title: String?, at now: Date) -> Bool {
        let isInCall = hold.update(isHeld: inCall, at: now) != nil
        let hasMoved = title != nil && self.title != nil && title != self.title
        let isOther = wasInCall && (!isInCall || hasMoved)
        wasInCall = isInCall
        self.title = isInCall ? title ?? self.title : nil
        return isOther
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
    private let isStopped = OSAllocatedUnfairLock(initialState: false)

    // Accessed only on `queue`.
    private var timer: DispatchSourceTimer?
    private let huddle = HuddleWindow()
    private var rules = NoticeRules()
    private var change = CallChange()
    private var config: Config
    private var told: Bool?
    /// The threads the notice was posted in. Coming back to a huddle doesn't post it again.
    private var threads: Set<String> = []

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

    /// Says in the call that transcription is off, if the call goes on and was told that it was on. `otto stop` waits 10 s
    /// for the recording to end, so a post in progress is broken off, and all of this takes less.
    func stop() {
        isStopped.withLock { $0 = true }
        let deadline = Date().addingTimeInterval(5)
        queue.async { [self] in
            guard timer != nil else { return }
            timer?.cancel()
            timer = nil
            config = settings() ?? config
            if rules.isSent, config.callNotice == true { sayItIsOff(by: deadline) }
            huddle.close()
        }
    }

    /// Returns once `stop` is done.
    func stopped() async {
        await withCheckedContinuation { done in queue.async { done.resume() } }
    }

    private func poll() {
        guard !isStopped.withLock({ $0 }) else { return }
        let holding = appsHoldingMic(callApps)
        var title: String?
        if isInSlack(holding), case .call(let name) = SlackCalls().state(windowTitles: titlesOfWindows(of: slackBundleID)) { title = name }
        if change.update(inCall: !holding.isEmpty, title: title, at: Date()) {
            rules = NoticeRules()
            record(told: nil)
        }
        config = settings() ?? config
        guard !rules.isSent, config.callNotice != false, let seen = look(holding) else { return }
        if case .others = seen { record(told: false) }
        // Nil while the menu bar app is asking the user whether to send it.
        guard config.callNotice == true else { return }
        // `HuddleWindow` reads only Slack and Teams; a call in another app has no window to find, so the user is asked.
        switch rules.next(seen, inCall: !holding.isEmpty, at: Date()) {
        case .none: break
        case .askUser:
            record(told: false)
            askUser()
        case .post:
            let result = post(config.callNoticeText, by: Date().addingTimeInterval(15), isCancelled: { [isStopped] in isStopped.withLock { $0 } },
                              isWanted: { !threads.contains($0) })
            rules.tried(result, at: Date())
            report("[notice: \(result == .sent ? "posted in the huddle's thread" : "not posted (\(result))")]")
            if rules.isSent { record(told: true) }
        }
    }

    private func isInSlack(_ holding: Set<String>) -> Bool {
        holding.contains { $0 == slackBundleID || $0.hasPrefix(slackBundleID + ".") }
    }

    /// Nil while the window redraws. A window of an app that doesn't use the mic, or isn't transcribed, doesn't count.
    private func look(_ holding: Set<String>) -> NoticeRules.Seen? {
        guard let tiles = huddle.tiles(), let app = huddle.bundleID,
              holding.contains(where: { $0 == app || $0.hasPrefix(app + ".") })
        else { return .nothing }
        if tiles.isEmpty { return nil }
        return evenAlone || tiles.contains { !$0.isSelf } ? .others(canPost: app == slackBundleID) : .alone
    }

    private func post(
        _ text: String, by deadline: Date, isCancelled: @escaping () -> Bool = { false }, isWanted: (String) -> Bool
    ) -> HuddleThread.Result {
        guard let (window, reader) = huddle.open else { return .notTaken }
        let thread = HuddleThread(window: window, reader: reader, deadline: deadline, isCancelled: isCancelled)
        let (result, id) = thread.post(text, isWanted: isWanted)
        if result == .sent, let id { threads.insert(id) }
        return result
    }

    private func sayItIsOff(by deadline: Date) {
        let holding = appsHoldingMic(callApps)
        guard isInSlack(holding) else { return }
        huddle.wake()  // the reader of the speaker names may have turned Slack's tree off
        while Date() < deadline.addingTimeInterval(-2) {
            if look(holding) == .others(canPost: true) {
                let result = post(noticeOfEnd, by: deadline, isWanted: { threads.contains($0) })
                report("[notice: end \(result == .sent ? "posted" : "not posted (\(result))")]")
                return
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    private func record(told: Bool?) {
        guard told != self.told else { return }
        self.told = told
        do {
            if let told {
                try JSONEncoder().encode(Record(told: told)).write(to: file, options: .atomic)
            } else {
                try FileManager.default.removeItem(at: file)
            }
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
