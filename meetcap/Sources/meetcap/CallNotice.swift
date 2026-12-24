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
    private var hasAskedUnseen = false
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
            guard now.timeIntervalSince(since) >= Self.patience, !hasAsked, !hasAskedUnseen else { return .none }
            // Perhaps nobody was there yet, so the user is asked again once others are seen and can't be told.
            hasAskedUnseen = true
            return .askUser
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
    private var apps: Set<String> = []
    private var title: String?

    /// `apps` are the call apps that use the mic. `title` is nil when no window tells it, which is no change.
    mutating func update(apps: Set<String>, title: String?, at now: Date) -> Bool {
        let wasInCall = !self.apps.isEmpty
        guard hold.update(isHeld: !apps.isEmpty, at: now) != nil else {
            (self.apps, self.title) = ([], nil)
            return wasInCall
        }
        let hasMoved = title != nil && self.title != nil && title != self.title
        let isOther = wasInCall && (hasMoved || !apps.isEmpty && apps != self.apps)
        if !apps.isEmpty { self.apps = apps }
        self.title = title ?? self.title
        return isOther
    }
}

/// The threads that were told, in a file next to the meetings: leaving a huddle and coming back can start another meeting,
/// and the others need not be told again. One that was told that transcription is off is forgotten.
struct ToldThreads {
    struct Entry: Codable, Equatable {
        var id: String
        /// False if the notice may not have got there. It isn't posted again, which could be twice.
        var isSure: Bool
    }

    static let limit = 50
    let file: URL
    private(set) var entries: [Entry]

    init(file: URL) {
        self.file = file
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))) ?? []
    }

    func contains(_ id: String) -> Bool { entries.contains { $0.id == id } }
    func isSure(_ id: String) -> Bool { entries.contains(Entry(id: id, isSure: true)) }
    mutating func add(_ id: String, isSure: Bool) { save(entries.filter { $0.id != id } + [Entry(id: id, isSure: isSure)]) }
    mutating func remove(_ id: String) { save(entries.filter { $0.id != id }) }

    private mutating func save(_ all: [Entry]) {
        entries = all.suffix(Self.limit)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
}

/// What a call window is named after: the channel, person or meeting. Nil if its title has another form.
func callTitle(ofWindow title: String, bundleID: String) -> String? {
    if bundleID == slackBundleID { return title.wholeMatch(of: /[*! ]*(.+) - .+ - Slack\W*/).map { String($0.1) } }
    let compact = "Meeting compact view | "
    let name = title.hasPrefix(compact) ? String(title.dropFirst(compact.count)) : title
    return name.isEmpty || name.contains(" | ") || name.hasPrefix("Microsoft Teams") ? nil : name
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
    /// When `stop` was called.
    private let stopTime = OSAllocatedUnfairLock<Date?>(initialState: nil)
    private let isDone = OSAllocatedUnfairLock(initialState: false)

    // Accessed only on `queue`.
    private var timer: DispatchSourceTimer?
    private let huddle = HuddleWindow()
    private var rules = NoticeRules()
    private var change = CallChange()
    private var config: Config
    private var told: Bool?
    private var threads: ToldThreads

    /// `settings` reads the config file again, since the user may answer whether to send the notice during the meeting.
    /// `evenAlone` posts with nobody else in the call, to test it.
    init(config: Config, callApps: [String], folder: URL, evenAlone: Bool, settings: @escaping @Sendable () -> Config?) {
        (self.config, self.callApps, self.evenAlone, self.settings) = (config, callApps, evenAlone, settings)
        file = folder.appendingPathComponent("notice.json")
        threads = ToldThreads(file: folder.deletingLastPathComponent().appendingPathComponent(".notices.json"))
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
        let now = Date(), deadline = now.addingTimeInterval(5)
        stopTime.withLock { $0 = $0 ?? now }
        queue.async { [self] in
            defer { isDone.withLock { $0 = true } }
            guard timer != nil else { return }
            timer?.cancel()
            timer = nil
            config = settings() ?? config
            if told == true, config.callNotice == true { sayItIsOff(by: deadline) }
            huddle.close()
        }
    }

    /// Returns once `stop` is done, or `seconds` after it was called: a Slack that doesn't answer must not hold up the end of
    /// a meeting.
    func stopped(within seconds: TimeInterval) async {
        let end = (stopTime.withLock { $0 } ?? Date()).addingTimeInterval(seconds)
        while !isDone.withLock({ $0 }), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func poll() {
        guard !isStopped else { return }
        let holding = appsHoldingMic(callApps), seen = look(holding)
        let title = huddle.open.flatMap { callTitle(ofWindow: $0.reader.title($0.window), bundleID: huddle.bundleID ?? "") }
        if change.update(apps: holding, title: title, at: Date()) {
            rules = NoticeRules()
            record(told: nil)
        }
        config = settings() ?? config
        guard !rules.isSent, config.callNotice != false, let seen else { return }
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
            var (result, thread) = post(
                config.callNoticeText, by: Date().addingTimeInterval(15), isCancelled: { [self] in isStopped },
                isWanted: { !threads.contains($0) })
            if let thread {
                if result == .sent || result == .unclear { threads.add(thread, isSure: result == .sent) }
                if result == .unwanted, !threads.isSure(thread) { result = .unclear }
            }
            rules.tried(result, at: Date())
            report("[notice: \(result == .sent ? "posted in the huddle's thread" : "not posted (\(result))")]")
            if rules.isSent { record(told: true) }
        }
    }

    private var isStopped: Bool { stopTime.withLock { $0 } != nil }

    private func isInSlack(_ holding: Set<String>) -> Bool {
        holding.contains { $0 == slackBundleID || $0.hasPrefix(slackBundleID + ".") }
    }

    /// Nil while the window redraws, and on the screen before a Teams meeting, where the mic is in use too.
    /// A window of an app that doesn't use the mic, or isn't transcribed, doesn't count.
    private func look(_ holding: Set<String>) -> NoticeRules.Seen? {
        guard let tiles = huddle.tiles(), let app = huddle.bundleID,
              holding.contains(where: { $0 == app || $0.hasPrefix(app + ".") })
        else {
            let isJoining = holding.contains(teamsBundleID)
                && titlesOfWindows(of: teamsBundleID).contains { $0.hasPrefix("Meeting join | ") }
            return isJoining ? nil : .nothing
        }
        if tiles.isEmpty { return nil }
        return evenAlone || tiles.contains { !$0.isSelf } ? .others(canPost: app == slackBundleID) : .alone
    }

    private func post(
        _ text: String, by deadline: Date, isCancelled: @escaping () -> Bool = { false }, isWanted: (String) -> Bool
    ) -> (result: HuddleThread.Result, thread: String?) {
        guard let (window, reader) = huddle.open else { return (.notTaken, nil) }
        return HuddleThread(window: window, reader: reader, deadline: deadline, isCancelled: isCancelled).post(text, isWanted: isWanted)
    }

    private func sayItIsOff(by deadline: Date) {
        let holding = appsHoldingMic(callApps)
        guard isInSlack(holding) else { return }
        while Date() < deadline.addingTimeInterval(-2) {
            if look(holding) == .others(canPost: true) {
                let (result, thread) = post(noticeOfEnd, by: deadline, isWanted: { threads.isSure($0) })
                if let thread, result == .sent || result == .unclear { threads.remove(thread) }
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
