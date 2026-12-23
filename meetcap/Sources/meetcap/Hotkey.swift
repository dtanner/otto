import AppKit
import Carbon.HIToolbox
import Foundation

/// A parsed shortcut such as `ctrl+opt+o`.
struct Shortcut: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    /// Key codes are positions on a US layout.
    private static let keys: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
        "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "space": kVK_Space, "return": kVK_Return, "escape": kVK_Escape, "tab": kVK_Tab,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7,
        "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12, "f13": kVK_F13,
        "f14": kVK_F14, "f15": kVK_F15, "f16": kVK_F16, "f17": kVK_F17, "f18": kVK_F18, "f19": kVK_F19,
    ]

    init(_ text: String) throws {
        let parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, let code = Self.keys[key] else { throw MeetcapError("hotkey \"\(text)\": unknown key") }
        var modifiers = 0
        for name in parts.dropLast() {
            switch name {
            case "cmd", "command": modifiers |= cmdKey
            case "ctrl", "control": modifiers |= controlKey
            case "opt", "option", "alt": modifiers |= optionKey
            case "shift": modifiers |= shiftKey
            default: throw MeetcapError("hotkey \"\(text)\": unknown modifier \"\(name)\"")
            }
        }
        let isFunctionKey = key.count > 1 && key.first == "f"
        guard isFunctionKey || modifiers & ~shiftKey != 0 else {
            throw MeetcapError("hotkey \"\(text)\" needs cmd, ctrl or opt; it would take over normal typing")
        }
        keyCode = UInt32(code)
        self.modifiers = UInt32(modifiers)
    }
}

/// One system-wide hotkey through Carbon, which needs no Accessibility or Input Monitoring permission.
@MainActor
final class Hotkey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void

    init(_ shortcut: Shortcut, action: @escaping @MainActor () -> Void) throws {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, _, context in
            let hotkey = Unmanaged<Hotkey>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { hotkey.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: OSType(0x6D63_6170), id: 1)  // "mcap"
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetEventDispatcherTarget(), 0, &key)
        guard status == noErr else {
            remove()
            throw MeetcapError("cannot register the hotkey (OSStatus \(status)); another app may hold it")
        }
    }

    func remove() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        (key, handler) = (nil, nil)
    }
}

/// Connects the trigger engine to the hotkey, the notes clock, the transcript lines and the sounds.
@MainActor
final class TriggerRun {
    private var hotkey: Hotkey?
    private var notes: Task<Void, Never>?
    private let consumer: Task<Void, Never>

    init(config: Config, asks: URL, lines: AsyncStream<WrittenLine>, listener: Listener, mute: CallMute?) throws {
        let writer = try EventWriter(url: asks)
        let engine = TriggerEngine(
            wakePhrases: config.wakePhrases, emit: { try writer.write($0) },
            cue: { cue in
                Task { @MainActor in NSSound(named: cue == .listening ? "Tink" : "Basso")?.play() }
            },
            isSpeaking: { await listener.isSpeaking })
        consumer = Task {
            for await line in lines {
                await engine.line(isUser: line.source != .call, start: line.start, end: line.end, text: line.text)
            }
        }
        mute?.whenMuted { time in
            Task {
                // What is said after a short mute gets its own line, or it would pass for part of the question.
                await listener.cut(startedBefore: time, at: time)
                await engine.muted(at: time)
            }
        }
        // A bad shortcut is a config mistake and stops the start; a shortcut another app holds leaves the wake phrase.
        let shortcut = try Shortcut(config.hotkey)
        do {
            hotkey = try Hotkey(shortcut) {
                // The next thing said after unmuting is for the call, not for Otto.
                if mute?.isMuted == true {
                    report("  (hotkey: ignored while muted in the call)")
                    NSSound(named: "Basso")?.play()
                    return
                }
                let now = Date()
                Task {
                    await listener.cut(startedBefore: now.addingTimeInterval(-TriggerEngine.grace))
                    await engine.hotkey(at: now)
                }
            }
        } catch {
            report("[triggers: \(error)]")
        }
        if config.notesIntervalMinutes > 0 {
            notes = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(config.notesIntervalMinutes * 60))
                    if !Task.isCancelled { await engine.notesTick() }
                }
            }
        }
        report("[triggers: \(hotkey == nil ? "no hotkey" : config.hotkey), \"\(config.wakePhrases.joined(separator: "\", \""))\" → \(asks.path)]")
    }

    /// Waits until every written line has been checked.
    func drain() async {
        await consumer.value
    }

    func stop() {
        hotkey?.remove()
        hotkey = nil
        notes?.cancel()
    }
}
