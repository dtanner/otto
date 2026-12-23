// ABOUTME: Decides when automatic call recording starts a meeting, and when it only says that it found no call window.
// ABOUTME: It never ends one: meetcap ends an automatic meeting itself, so that also happens when this app is closed.

import Calls
import Foundation

struct CallRules {
    enum Step: Equatable {
        case record(Call)
        /// The apps have used the mic for a while, with no window that looks like a call.
        case notRecognized(apps: Set<String>)
    }

    /// The meeting being recorded when a call starts.
    enum Active { case none, going, ending }

    /// The mic has to be in use this long first, so a brief use of it is no call.
    static let minimumHold: TimeInterval = 3
    static let unrecognizedAfter: TimeInterval = 30

    private var hold = MicHold()
    private var lastCall: Call?
    /// Whether the call going on needs nothing more. One meeting covers all calls until no app uses the mic, and a call
    /// the user ended the meeting of, or recorded themselves, is not recorded again.
    private var isHandled = false
    private var isReported = false

    /// Call about once a second.
    mutating func check(_ reading: CallReading, active: Active, at now: Date) -> Step? {
        guard let since = hold.update(isHeld: !reading.apps.isEmpty, at: now) else {
            (lastCall, isHandled, isReported) = (nil, false, false)
            return nil
        }
        // A window can have another name for a moment while it opens, so a call has to be seen twice.
        let call = reading.call == lastCall ? reading.call : nil
        lastCall = reading.call
        guard !isHandled, !reading.apps.isEmpty else { return nil }
        let held = now.timeIntervalSince(since)
        if let call, held >= Self.minimumHold {
            // The last call's meeting may still be writing its last lines.
            if active == .ending { return nil }
            isHandled = true
            return active == .none ? .record(call) : nil
        }
        if reading.call == nil, !reading.isJoining, !isReported, active == .none, held >= Self.unrecognizedAfter {
            isReported = true
            return .notRecognized(apps: reading.apps)
        }
        return nil
    }
}
