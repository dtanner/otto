// ABOUTME: Waits for the end of the call that an automatic meeting records.
// ABOUTME: Also `meetcap calls`, which prints what automatic call recording sees.

import ApplicationServices
import Calls
import Foundation

/// Returns once no call app has used the mic for a few seconds. The meeting began because of a call, so one that ended
/// while the speech models loaded counts too.
func callToEnd(apps: [String]) async {
    var hold = MicHold(since: Date(), longestGap: MicHold.longestGapInMeeting)
    while !Task.isCancelled {
        let isHeld = await Task.detached { !appsHoldingMic(apps).isEmpty }.value
        if hold.update(isHeld: isHeld, at: Date()) == nil { return }
        try? await Task.sleep(for: .seconds(1))
    }
}

func watchCalls(apps: [String], seconds: TimeInterval) async throws {
    if !AXIsProcessTrusted() {
        report("[no Accessibility permission, so no call can be found: allow your terminal app in System Settings > "
            + "Privacy & Security > Accessibility]")
    }
    let watcher = CallWatcher(apps: apps)
    let clock = DateFormatter()
    clock.dateFormat = "HH:mm:ss"
    let end = Date().addingTimeInterval(seconds)
    var last: CallReading?
    repeat {
        let reading = await watcher.read()
        if reading != last {
            let mic = reading.apps.isEmpty ? "no call app uses the mic" : "mic: " + reading.apps.sorted().joined(separator: ", ")
            let call = reading.call.map { "\($0.name) \"\($0.title)\"" } ?? (reading.isJoining ? "joining" : "no call")
            print("\(clock.string(from: Date())) \(call); \(mic)")
            last = reading
        }
        if seconds > 0 { try await Task.sleep(for: .seconds(1)) }
    } while Date() < end
}
