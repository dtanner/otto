import AppKit
import Carbon.HIToolbox
import Foundation

/// One line of asks.txt, which the meeting's Claude Code session watches.
struct TriggerEvent: Codable, Equatable {
    enum Kind: String, Codable { case ask, notes, stop }
    enum Source: String, Codable { case hotkey, wake }
    var type: Kind
    var source: Source?
    var text: String?
    /// Local time with offset. For an ask, when the instruction was spoken.
    var ts: String

    init(_ type: Kind, source: Source? = nil, text: String? = nil, at time: Date) {
        self.type = type
        self.source = source
        self.text = text
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        ts = formatter.string(from: time)
    }
}

/// Appends one JSON line per event. Opened with O_APPEND, because `otto stop` appends to the same file.
final class EventWriter: Sendable {
    private let handle: FileHandle

    init(url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { throw MeetcapError("cannot open \(url.path): \(String(cString: strerror(errno)))") }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func write(_ event: TriggerEvent) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try handle.write(contentsOf: encoder.encode(event) + Data("\n".utf8))
    }
}

/// Turns the mic lines, the hotkey and the clock into events.
///
/// The hotkey, and a wake phrase with nothing after it, arm the engine: the next utterance that starts within
/// `timeout` becomes the ask. Lines arrive one to two seconds after they were spoken, so what counts is when an
/// utterance started, not when its line came in.
actor TriggerEngine {
    /// An utterance that began this shortly before the arming still counts as the instruction (speaking while
    /// pressing the key; utterance starts also include 0.5 s of pre-roll). One open for longer is cut at the press.
    static let grace: TimeInterval = 1.5

    enum Cue: Sendable { case listening, timedOut }

    private struct Armed {
        let id: Int
        let source: TriggerEvent.Source
        let from: Date
        var until: Date
    }

    private let matcher: WakePhraseMatcher
    private let timeout: TimeInterval
    private let emit: @Sendable (TriggerEvent) throws -> Void
    private let cue: @Sendable (Cue) -> Void
    private let isSpeaking: @Sendable () async -> Bool
    private var armed: Armed?
    private var nextID = 0
    private var linesSinceNotes = 0
    private var lastMute = Date.distantPast

    init(
        wakePhrases: [String], timeout: TimeInterval = 10, emit: @escaping @Sendable (TriggerEvent) throws -> Void,
        cue: @escaping @Sendable (Cue) -> Void, isSpeaking: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.isSpeaking = isSpeaking
        matcher = WakePhraseMatcher(phrases: wakePhrases)
        self.timeout = timeout
        self.emit = emit
        self.cue = cue
    }

    func hotkey(at time: Date) {
        arm(.hotkey, from: time.addingTimeInterval(-Self.grace), asked: time, now: time)
    }

    /// The user muted in the call. What is said after unmuting is for the call, so only an instruction that began before
    /// still counts.
    func muted(at time: Date) {
        lastMute = time
        if let armed { self.armed?.until = min(armed.until, time) }
    }

    /// A finished line. `isUser` marks the mic, the only stream that can trigger anything.
    func line(isUser: Bool, start: Date, end: Date, text: String, now: Date = Date()) {
        linesSinceNotes += 1
        guard isUser else { return }
        let afterPhrase = matcher.instruction(in: text)
        if let armed, start >= armed.from {
            if start <= armed.until {
                let instruction = afterPhrase ?? text
                // "Hey Otto" said after the key press: keep listening for the instruction.
                guard Self.hasWords(instruction) else { return arm(armed.source, from: end, asked: start, now: now) }
                self.armed = nil
                return send(TriggerEvent(.ask, source: armed.source, text: instruction, at: start))
            }
            self.armed = nil
        }
        guard let afterPhrase else { return }
        if Self.hasWords(afterPhrase) {
            send(TriggerEvent(.ask, source: .wake, text: afterPhrase, at: start))
        } else {
            arm(.wake, from: end.addingTimeInterval(-Self.grace), asked: start, now: now)
        }
    }

    /// A notes tick, skipped when nothing was said since the last one: each tick costs a Claude call.
    func notesTick(at time: Date = Date()) {
        guard linesSinceNotes > 0 else { return report("  (notes tick skipped: no new lines)") }
        linesSinceNotes = 0
        send(TriggerEvent(.notes, at: time))
    }

    /// `asked` is when the key was pressed or the line with the phrase began, which can be before a mute that is already
    /// known.
    private func arm(_ source: TriggerEvent.Source, from: Date, asked: Date, now: Date) {
        nextID += 1
        let id = nextID
        let until = now.addingTimeInterval(timeout)
        armed = Armed(id: id, source: source, from: from, until: lastMute >= asked ? min(until, lastMute) : until)
        cue(.listening)
        report("  (\(source.rawValue): listening for the instruction)")
        Task {
            try? await Task.sleep(for: .seconds(timeout))
            // Someone who started in time may still be talking; then 3 s covers transcription and the bleed hold.
            while await isSpeaking() { try? await Task.sleep(for: .milliseconds(250)) }
            try? await Task.sleep(for: .seconds(3))
            self.expire(id)
        }
    }

    private func expire(_ id: Int) {
        guard let armed, armed.id == id else { return }
        self.armed = nil
        cue(.timedOut)
        report("  (\(armed.source.rawValue): no instruction heard)")
    }

    private func send(_ event: TriggerEvent) {
        do {
            try emit(event)
            report("  (event: \(event.type.rawValue)\(event.source.map { " from \($0.rawValue)" } ?? ""))")
        } catch {
            report("asks file write failed: \(error)")
        }
    }

    private static func hasWords(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }
}
