@preconcurrency import AVFoundation
import Calls
import CoreAudio
import Darwin
import Foundation
import os

/// Call audio from Teams/Slack via a Core Audio process tap (macOS 14.4+), converted to 16 kHz mono.
///
/// The tap is a stereo mixdown of every audio process whose bundle ID starts with one of `apps` (so helper
/// processes such as `com.tinyspeck.slackmacgap.helper` are included) or whose executable name equals one.
/// When Core Audio reports a change to its process list or default output device (and every 5 s as a backstop),
/// the matching set is checked and the tap rebuilt if it changed, so an app that starts, quits or opens a new
/// audio helper mid-run is picked up. With no matching process, no frames flow and the pipeline waits.
final class CallCapture: @unchecked Sendable {
    private let apps: [String]
    private let meter: Bool
    private let queue = DispatchQueue(label: "meetcap.call")
    /// IO callbacks run here, apart from `queue`, so stopping the device from `queue` cannot deadlock.
    private let ioQueue = DispatchQueue(label: "meetcap.call.io", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var listener: AudioObjectPropertyListenerBlock?
    private var continuation: AsyncStream<AudioFrame>.Continuation?

    // Accessed only on `queue`.
    private var signature: Signature?
    private var tap: ActiveTap?
    private var warnedSilence = false

    struct Signature: Equatable {
        var processes: [AudioObjectID]
        var outputUID: String
    }

    init(apps: [String], meter: Bool) {
        self.apps = apps
        self.meter = meter
    }

    func start() -> AsyncStream<AudioFrame> {
        let (stream, continuation) = AsyncStream.makeStream(of: AudioFrame.self, bufferingPolicy: .unbounded)
        self.continuation = continuation
        report("[call: watching for \(apps.joined(separator: ", "))]")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(5))
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        self.timer = timer
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }
        for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice] {
            var addr = address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, listener)
        }
        self.listener = listener
        return stream
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            if let listener {
                for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice] {
                    var addr = address(selector)
                    AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, listener)
                }
                self.listener = nil
            }
            tap?.close()
            tap = nil
            continuation?.finish()
        }
    }

    private func refresh() {
        let matched = matchingProcesses(apps: apps)
        let next = Signature(processes: matched.map(\.object).sorted(), outputUID: (try? defaultOutputUID()) ?? "")
        if let tap { checkSilence(tap.stats(), matched) }
        guard next != signature else { return }
        signature = next

        if tap != nil {
            tap?.close()
            tap = nil
            // Closes an utterance cut off by the detach instead of leaving it open until audio returns.
            continuation?.yield(AudioFrame(samples: [Float](repeating: 0, count: 3 * sampleRate), arrival: Date()))
        }
        guard !matched.isEmpty else {
            report("[call: no matching audio process; waiting]")
            return
        }
        let names = matched.map { "\($0.name) (\($0.pid))" }.joined(separator: ", ")
        do {
            tap = try ActiveTap(processes: matched.map(\.object), meter: meter, queue: ioQueue) {
                [continuation] frame in continuation?.yield(frame)
            }
            report("[call: tapping \(names)]")
        } catch {
            report("[call: tap failed for \(names): \(error); retrying on next change]")
        }
    }

    /// Without the system-audio permission a tap delivers exact zeros and no error, so warn when a tapped
    /// process says it is playing but nothing comes through.
    private func checkSilence(_ stats: (callbacks: Int, frames: Int, peak: Float), _ processes: [AudioProcess]) {
        if meter { report("  [call tap: \(stats.callbacks) buffers, \(stats.frames) frames]") }
        let playing = processes.contains {
            ((try? read($0.object, kAudioProcessPropertyIsRunningOutput, UInt32.self)) ?? 0) != 0
        }
        guard playing, stats.frames > 0, stats.peak == 0 else { return }
        if !warnedSilence {
            report("[call: tapped app is playing but the tap hears exact silence; allow Otto in System Settings > "
                + "Privacy & Security > Screen & System Audio Recording (System Audio Recording Only)]")
        }
        warnedSilence = true
    }
}

/// One process tap plus the private aggregate device that delivers its audio.
private final class ActiveTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    /// IO callbacks and frames since the last `stats()`.
    private let counters = OSAllocatedUnfairLock(initialState: (callbacks: 0, frames: 0, peak: Float(0)))

    /// Buffers, frames and peak level since the last call.
    func stats() -> (callbacks: Int, frames: Int, peak: Float) {
        counters.withLock { state in
            defer { state = (0, 0, 0) }
            return state
        }
    }

    init(
        processes: [AudioObjectID], meter: Bool, queue: DispatchQueue,
        deliver: @escaping @Sendable (AudioFrame) -> Void
    ) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "meetcap call tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tapID), "create process tap")

        do {
            // Tap-only: no sub-device, so the aggregate runs on the tap's clock and opens no hardware input.
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "meetcap call",
                kAudioAggregateDeviceUIDKey: "meetcap-call-" + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString],
                ],
            ]
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID), "create aggregate device")

            var asbd = try read(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription.self)
            guard let format = AVAudioFormat(streamDescription: &asbd) else {
                throw MeetcapError("unsupported tap format \(asbd)")
            }
            report("[call: tap format \(Int(format.sampleRate)) Hz, \(format.channelCount) ch]")
            guard format.isInterleaved, format.commonFormat == .pcmFormatFloat32 else {
                throw MeetcapError("expected interleaved float from the tap, got \(format)")
            }
            let resampler = try StreamResampler(inputRate: format.sampleRate, channel: nil, meter: meter, label: "call")

            try check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue) { [unowned self] _, inputData, inputTime, _, _ in
                // Taps deliver interleaved float. Were a sub-device added, its input streams would come first, so the
                // tap's stream is taken as the last buffer.
                let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
                guard let last = list.last, last.mNumberChannels == format.channelCount else { return }
                var single = AudioBufferList(mNumberBuffers: 1, mBuffers: last)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: &single, deallocator: nil)
                else { return }
                let data = buffer.floatChannelData![0]
                let count = Int(buffer.frameLength) * Int(format.channelCount)
                let peak = UnsafeBufferPointer(start: data, count: count).reduce(Float(0)) { max($0, abs($1)) }
                counters.withLock {
                    $0.callbacks += 1
                    $0.frames += Int(buffer.frameLength)
                    $0.peak = max($0.peak, peak)
                }
                if let frame = resampler.frame(buffer, hostTime: inputTime.pointee.mHostTime) { deliver(frame) }
            }, "create IO proc")
            try check(AudioDeviceStart(deviceID, procID), "start aggregate device")
        } catch {
            close()
            throw error
        }
    }

    func close() {
        if deviceID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(deviceID, procID)
                AudioDeviceDestroyIOProcID(deviceID, procID)
            }
            AudioHardwareDestroyAggregateDevice(deviceID)
            deviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        procID = nil
    }
}

private func defaultOutputUID() throws -> String {
    let device = try read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID.self)
    return try readString(device, kAudioDevicePropertyDeviceUID)
}
