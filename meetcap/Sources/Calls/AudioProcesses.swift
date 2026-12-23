// ABOUTME: Which processes Core Audio sees playing or recording, matched to the call apps.
// ABOUTME: Also the helpers that read Core Audio properties. None of it needs a permission.

import CoreAudio
import Darwin
import Foundation

package struct AudioProcess {
    package let object: AudioObjectID
    package let pid: pid_t
    package let name: String
}

package struct MeetcapError: Error, CustomStringConvertible {
    package let description: String
    package init(_ description: String) { self.description = description }
}

/// The audio processes of the call apps, helpers included.
package func matchingProcesses(apps: [String]) -> [AudioProcess] {
    guard let objects = try? readArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, AudioObjectID.self)
    else { return [] }
    return objects.compactMap { object in
        let bundleID = (try? readString(object, kAudioProcessPropertyBundleID)) ?? ""
        let pid = (try? read(object, kAudioProcessPropertyPID, pid_t.self)) ?? -1
        let name = executableName(pid)
        let match = apps.contains { app in
            (!bundleID.isEmpty && (bundleID == app || bundleID.hasPrefix(app + "."))) || name == app
        }
        return match ? AudioProcess(object: object, pid: pid, name: bundleID.isEmpty ? name : bundleID) : nil
    }
}

/// The call apps that are using a microphone now, which Teams and Slack do during a call, also while muted.
package func appsHoldingMic(_ apps: [String]) -> Set<String> {
    Set(apps.filter { app in
        matchingProcesses(apps: [app]).contains {
            ((try? read($0.object, kAudioProcessPropertyIsRunningInput, UInt32.self)) ?? 0) != 0
        }
    })
}

/// Every process Core Audio knows as an audio client: object, pid, bundle ID, executable, and whether it is
/// playing or recording now. For finding the bundle IDs of a call app and its helpers.
package func listAudioProcesses() throws -> [String] {
    let objects = try readArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, AudioObjectID.self)
    return objects.map { object in
        let bundleID = (try? readString(object, kAudioProcessPropertyBundleID)) ?? ""
        let pid = (try? read(object, kAudioProcessPropertyPID, pid_t.self)) ?? -1
        let output = ((try? read(object, kAudioProcessPropertyIsRunningOutput, UInt32.self)) ?? 0) != 0
        let input = ((try? read(object, kAudioProcessPropertyIsRunningInput, UInt32.self)) ?? 0) != 0
        let state = [output ? "playing" : nil, input ? "recording" : nil].compactMap { $0 }.joined(separator: ",")
        return "\(pid)\t\(bundleID.isEmpty ? "-" : bundleID)\t\(executableName(pid))\t\(state)"
    }
}

// MARK: - Core Audio property helpers

package func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
        mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

package func check(_ status: OSStatus, _ what: String) throws {
    guard status == noErr else { throw MeetcapError("\(what) failed (OSStatus \(status))") }
}

package func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _: T.Type) throws -> T {
    var addr = address(selector)
    var size = UInt32(MemoryLayout<T>.size)
    let value = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
    defer { value.deallocate() }
    try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, value), "read property \(selector)")
    return value.load(as: T.self)
}

package func readArray<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _: T.Type) throws -> [T] {
    var addr = address(selector)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size), "size of property \(selector)")
    let count = Int(size) / MemoryLayout<T>.stride
    guard count > 0 else { return [] }
    let values = UnsafeMutablePointer<T>.allocate(capacity: count)
    defer { values.deallocate() }
    try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, values), "read property \(selector)")
    return Array(UnsafeBufferPointer(start: values, count: Int(size) / MemoryLayout<T>.stride))
}

package func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
    var addr = address(selector)
    var size = UInt32(MemoryLayout<CFString?>.size)
    var value: Unmanaged<CFString>?
    try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value), "read property \(selector)")
    return value?.takeRetainedValue() as String? ?? ""
}

private func executableName(_ pid: pid_t) -> String {
    guard pid > 0 else { return "" }
    var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
    let length = proc_pidpath(pid, &path, UInt32(path.count))
    guard length > 0 else { return "" }
    return URL(fileURLWithPath: String(decoding: path.prefix(Int(length)), as: UTF8.self)).lastPathComponent
}
