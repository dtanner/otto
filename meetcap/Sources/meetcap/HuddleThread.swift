// ABOUTME: Posts a message in the thread of the open Slack huddle, through Accessibility and without the keyboard focus.
// ABOUTME: It writes only in an empty message box of the huddle's own thread, and never in the channel.

import ApplicationServices
import Calls
import Foundation

/// The thread panel in a huddle's window (Slack 4.53, English).
struct HuddleThread {
    enum Result: Equatable {
        case sent
        /// The caller didn't want it in this thread.
        case unwanted
        /// Something is typed in the box already, or the message would go to the channel too.
        case inUse
        /// Slack has no such panel, or didn't take the text. Nothing was posted.
        case notTaken
        /// Send was pressed, but the text is still there or can't be seen, so it may have been posted.
        case unclear
    }

    private static let composerID = "-huddle_threads_input"

    let window: AXUIElement
    let reader: AXReader
    /// Nothing is waited for after this.
    let deadline: Date
    var isCancelled: () -> Bool = { false }

    /// `isWanted` gets the thread's id, which no other huddle has. Returns that id too, nil if there was no thread to read.
    func post(_ text: String, isWanted: (String) -> Bool) -> (result: Result, thread: String?) {
        var opened = false
        if !isOpen {
            guard let toggle = find(kAXButtonRole, "Show/hide Thread", in: window) else { return (.notTaken, nil) }
            AXUIElementPerformAction(toggle, kAXPressAction as CFString)
            opened = true
        }
        defer { if opened { close() } }
        guard wait(5, until: { composer != nil && box != nil }), let thread = composer?.id else { return (.notTaken, nil) }
        guard isWanted(thread) else { return (.unwanted, thread) }
        return (fill(with: text), thread)
    }

    private func fill(with text: String) -> Result {
        guard let box else { return .notTaken }
        guard staysInThread else { return .inUse }
        // Read last, right before it is set: the user may be starting to type.
        guard let typed = value(box) else { return .notTaken }
        guard Self.words(typed).isEmpty else { return .inUse }
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, text as CFString)
        // Slack may draw the box again, so it is looked up each time.
        let isTaken = { Self.isSame(self.box.flatMap(value) ?? "", as: text) }
        guard wait(3, until: { isTaken() && send != nil }), !isCancelled(), staysInThread, isTaken(), let send else {
            report("  (notice: text in the box: \(isTaken()), Send is on: \(send != nil), only to the thread: \(staysInThread))")
            remove(text, from: box)
            return .notTaken
        }
        AXUIElementPerformAction(send, kAXPressAction as CFString)
        // Also when cancelled, to know whether it was sent.
        let end = min(deadline, Date().addingTimeInterval(3))
        while Date() < end {
            // The text is gone, and the user may be typing already.
            if let now = self.box.flatMap(value), Self.remainder(of: now, without: text) == nil { return .sent }
            Thread.sleep(forTimeInterval: 0.2)
        }
        remove(text, from: box)
        return .unclear
    }

    /// By letters and digits only: Slack makes quotes curly and may change other signs and spaces.
    static func isSame(_ typed: String, as text: String) -> Bool {
        let letters = { (text: String) in text.filter { $0.isLetter || $0.isNumber } }
        return !letters(typed).isEmpty && letters(typed) == letters(text)
    }

    /// An empty box holds a line break.
    static func words(_ text: String) -> [Substring] {
        text.split { $0.isWhitespace || $0 == "\u{200B}" || $0 == "\u{FEFF}" }
    }

    /// What the user typed next to `text` in the box, which was empty before; "" for nothing. Nil if `text` isn't in it.
    static func remainder(of typed: String, without text: String) -> String? {
        if isSame(typed, as: text) { return "" }
        let straight = { (text: String) in
            text.replacing(/[\u{2018}\u{2019}]/, with: "'").replacing(/[\u{201C}\u{201D}]/, with: "\"")
        }
        let typed = straight(typed), text = straight(text)
        if let own = typed.range(of: text) {
            return typed.replacingCharacters(in: own, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Slack changed a part of it, such as an emoji's name. With more words than `text`, some are the user's, and with far
        // fewer, all may be.
        let found = words(typed), given = words(text)
        return found.count <= given.count && 5 * found.filter(given.contains).count >= 4 * given.count ? "" : nil
    }

    private var isOpen: Bool { find(kAXGroupRole, "Huddle thread", in: window) != nil }

    /// The part of the panel with the message box, its checkbox and Send. Its id names the thread. Slack may take a moment
    /// to load it.
    private var composer: (element: AXUIElement, id: String)? {
        var id = ""
        let element = first(under: window) { node in
            guard node.domID.hasSuffix(Self.composerID) else { return false }
            id = String(node.domID.dropLast(Self.composerID.count))
            return true
        }
        return element.map { ($0, id) }
    }

    private var box: AXUIElement? {
        composer.flatMap { first(under: $0.element) { $0.role == kAXTextAreaRole } }
    }

    /// The Send button, once Slack has noticed that there is something to send.
    private var send: AXUIElement? {
        guard let button = composer.flatMap({ find(kAXButtonRole, "Send now", in: $0.element) }) else { return nil }
        return attribute(button, kAXEnabledAttribute) as? Bool == true ? button : nil
    }

    /// Whether "Also send to #channel" is there and not ticked.
    private var staysInThread: Bool {
        let checkbox = composer.flatMap { first(under: $0.element) { $0.domID.contains("broadcast_checkbox") } }
        return checkbox.map { (attribute($0, kAXValueAttribute) as? NSNumber)?.boolValue == false } ?? false
    }

    private func close() {
        // Someone may have begun to type there.
        if let typed = box.flatMap(value), !Self.words(typed).isEmpty { return }
        if let hide = find(kAXButtonRole, "Hide thread", in: window) { AXUIElementPerformAction(hide, kAXPressAction as CFString) }
    }

    /// Also from the box as it was, because a search may find nothing once the deadline has passed.
    private func remove(_ text: String, from box: AXUIElement) {
        for box in [box, self.box].compactMap({ $0 }) {
            guard let rest = Self.remainder(of: value(box) ?? "", without: text) else { continue }
            AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, rest as CFString)
        }
    }

    /// Goes on a little after the deadline, to clean up. A window with many messages takes time to read.
    private func first(under root: AXUIElement, where matches: (AXNode) -> Bool) -> AXUIElement? {
        reader.first(under: root, isCancelled: { Date() > deadline.addingTimeInterval(1) }, where: matches)
    }

    private func find(_ role: String, _ title: String, in root: AXUIElement) -> AXUIElement? {
        first(under: root) { $0.role == role && $0.title == title }
    }

    private func value(_ element: AXUIElement) -> String? { attribute(element, kAXValueAttribute) as? String }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func wait(_ seconds: TimeInterval, until isDone: () -> Bool) -> Bool {
        let end = min(deadline, Date().addingTimeInterval(seconds))
        while !isDone() {
            guard Date() < end, !isCancelled() else { return false }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return true
    }
}
