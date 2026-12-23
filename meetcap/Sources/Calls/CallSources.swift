// ABOUTME: Tells from a call app's windows whether a call is going: one source per call app.
// ABOUTME: The watcher asks them only while their app uses the mic, so a quiet Mac costs next to nothing.

import AppKit
import Foundation

package enum CallState: Equatable, Sendable {
    case none
    /// On the screen before a call, where the app already uses the mic.
    case joining
    /// `title` is the channel, person or meeting the call is named after.
    case call(title: String)
}

/// How one call app shows a call. Another app gets its own source, listed in `CallWatcher.sources`.
package protocol CallSource: Sendable {
    var bundleID: String { get }
    /// What to call the app's calls.
    var callName: String { get }
    mutating func state(windowTitles: [String]) -> CallState
}

/// Slack (4.53) names its windows "<view> - <workspace> - Slack". The huddle window is "billing - Acme - Slack". While it
/// is open the main window ends in "[Main]", and says "billing (Channel)" or "Priya Shah (DM)" where the huddle doesn't.
/// The main window can also show "Threads - Acme - Slack", so the huddle window counts only next to a "[Main]" one, and
/// never by the name of such a view, which a second ordinary window can show.
package struct SlackCalls: CallSource {
    package let bundleID = "com.tinyspeck.slackmacgap"
    package let callName = "slack-huddle"
    /// In English. Channels have no capitals, so only a person could have such a name.
    private static let views: Set = [
        "Activity", "All unreads", "Apps", "Automations", "Canvases", "Channels", "Directories", "DMs", "Drafts & sent",
        "Files", "Home", "Huddles", "Later", "Lists", "People", "Search", "Threads", "Unreads"
    ]

    package init() {}

    package func state(windowTitles: [String]) -> CallState {
        guard windowTitles.contains(where: { $0.contains(" - Slack [Main]") }) else { return .none }
        for title in windowTitles where !title.contains("[Main]") {
            // Signs such as a loudspeaker can follow the name of the app.
            guard let match = title.wholeMatch(of: /(.+) - .+ - Slack\W*/) else { continue }
            let name = String(match.1)
            if !name.hasSuffix(" (Channel)"), !name.hasSuffix(" (DM)"), !Self.views.contains(name) {
                return .call(title: name)
            }
        }
        return .none
    }
}

/// Teams (26304, English) names its windows "<section> | <what it shows>", such as "Chat | Billing". Before a call there is
/// "Meeting join | Billing", during one a window named only "Billing", and "Meeting compact view | Billing" when that
/// window is minimized or the screen is shared.
package struct TeamsCalls: CallSource {
    package let bundleID = "com.microsoft.teams2"
    package let callName = "teams-meeting"
    /// The meeting on the join screen, to know its window even if the name has a " | " in it.
    private var joining: String?

    package init() {}

    package mutating func state(windowTitles: [String]) -> CallState {
        for title in windowTitles {
            if let name = title.after("Meeting compact view | ") { return .call(title: name) }
        }
        if let name = windowTitles.lazy.compactMap({ $0.after("Meeting join | ") }).first {
            joining = name
            return .joining
        }
        if let joining, windowTitles.contains(joining) { return .call(title: joining) }
        // A window that is just opening is named "Microsoft Teams - New Window", then "teams.microsoft.com/v2/".
        let other = windowTitles.first {
            !$0.isEmpty && !$0.contains(" | ") && !$0.hasPrefix("Microsoft Teams") && !$0.hasPrefix("teams.microsoft.com/")
                && $0 != "Sharing control bar"
        }
        return other.map { .call(title: $0) } ?? .none
    }
}

private extension String {
    /// The rest of the text after `prefix`; nil without it, or with nothing after it.
    func after(_ prefix: String) -> String? {
        hasPrefix(prefix) && count > prefix.count ? String(dropFirst(prefix.count)) : nil
    }
}

package struct Call: Equatable, Sendable {
    /// What kind of call it is, such as "slack-huddle".
    package let name: String
    package let title: String

    package init(name: String, title: String) {
        (self.name, self.title) = (name, title)
    }
}

/// What the call apps are doing at one moment.
package struct CallReading: Equatable, Sendable {
    /// The call apps that use the mic.
    package var apps: Set<String>
    /// The first call found.
    package var call: Call?
    package var isJoining: Bool

    package init(apps: Set<String> = [], call: Call? = nil, isJoining: Bool = false) {
        (self.apps, self.call, self.isJoining) = (apps, call, isJoining)
    }
}

package actor CallWatcher {
    package static let sources: [any CallSource] = [SlackCalls(), TeamsCalls()]

    private let apps: [String]
    private var sources: [any CallSource]
    private let holdingMic: @Sendable ([String]) -> Set<String>
    private let windowTitles: @Sendable (String) -> [String]

    /// Watches the call apps in `apps`; one without a source is only seen using the mic.
    package init(
        apps: [String], sources: [any CallSource] = CallWatcher.sources,
        holdingMic: @escaping @Sendable ([String]) -> Set<String> = { appsHoldingMic($0) },
        windowTitles: @escaping @Sendable (String) -> [String] = { titlesOfWindows(of: $0) }
    ) {
        self.apps = apps
        self.sources = sources.filter { apps.contains($0.bundleID) }
        (self.holdingMic, self.windowTitles) = (holdingMic, windowTitles)
    }

    package func read() -> CallReading {
        var reading = CallReading(apps: holdingMic(apps))
        for index in sources.indices where reading.apps.contains(sources[index].bundleID) {
            switch sources[index].state(windowTitles: windowTitles(sources[index].bundleID)) {
            case .none: break
            case .joining: reading.isJoining = true
            case .call(let title): reading.call = reading.call ?? Call(name: sources[index].callName, title: title)
            }
        }
        return reading
    }
}

/// None without the Accessibility permission.
package func titlesOfWindows(of bundleID: String) -> [String] {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return [] }
    let reader = AXReader(pid: app.processIdentifier)
    return reader.windows().map(reader.title)
}

/// Since when the call apps have used the mic, which they do for as long as a call lasts, also while muted. Slack lets go
/// for about a second while it joins, so only a longer gap counts as the end.
package struct MicHold {
    package static let longestGap: TimeInterval = 3
    /// For the recorder. Longer than the menu bar app's, so that one is always ready to record again if a call goes on
    /// after the meeting ended.
    package static let longestGapInMeeting: TimeInterval = 6

    package private(set) var since: Date?
    private var gapSince: Date?
    private let longestGap: TimeInterval

    package init(since: Date? = nil, longestGap: TimeInterval = MicHold.longestGap) {
        (self.since, self.longestGap) = (since, longestGap)
    }

    /// Call about once a second. Returns `since`, which is nil once the gap is too long. The gap starts with the first
    /// reading that finds no app, so the time a Mac slept doesn't count as one.
    @discardableResult
    package mutating func update(isHeld: Bool, at now: Date) -> Date? {
        if isHeld {
            since = since ?? now
            gapSince = nil
        } else if since != nil {
            let gap = gapSince ?? now
            gapSince = gap
            if now.timeIntervalSince(gap) >= longestGap { (since, gapSince) = (nil, nil) }
        }
        return since
    }
}
