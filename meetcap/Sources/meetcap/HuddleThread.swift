// ABOUTME: Posts a message in the thread of the open Slack huddle, through Accessibility and without the keyboard focus.
// ABOUTME: It writes only in an empty message box of the huddle's own thread, and never in the channel.

import ApplicationServices
import Calls
import Foundation

/// The thread panel in a huddle's window (Slack 4.53, English).
struct HuddleThread {
    enum Result: Equatable {
        case sent
        /// Something is typed in the box already, or the message would go to the channel too.
        case inUse
        /// Slack has no such panel, or didn't take the text. Nothing was posted.
        case notTaken
        /// Send was pressed, but the text is still there or can't be seen, so it may have been posted.
        case unclear
    }

    let window: AXUIElement
    let reader: AXReader
    /// Nothing is waited for after this.
    let deadline: Date

    func post(_ text: String) -> Result {
        var opened = false
        if panel == nil {
            guard let toggle = find(kAXButtonRole, "Show/hide Thread", in: window) else { return .notTaken }
            AXUIElementPerformAction(toggle, kAXPressAction as CFString)
            opened = true
        }
        defer { if opened { close() } }
        guard wait(5, until: { box != nil }), let box, let typed = value(box) else { return .notTaken }
        guard Self.words(typed).isEmpty, !goesToChannel else { return .inUse }

        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, text as CFString)
        let isTaken = { Self.words(value(box) ?? "") == Self.words(text) }
        guard wait(3, until: { isTaken() && send != nil }), isTaken(), let send else {
            if isTaken() { clear(box) }
            return .notTaken
        }
        AXUIElementPerformAction(send, kAXPressAction as CFString)
        // Slack may draw the box again, so it is looked up each time.
        if wait(5, until: { self.box.flatMap(value).map { Self.words($0).isEmpty } ?? false }) { return .sent }
        if isTaken() { clear(box) }
        return .unclear
    }

    /// An empty box holds a line break, and Slack may use other spaces than those it was given.
    static func words(_ text: String) -> [Substring] {
        text.split { $0.isWhitespace || $0 == "\u{200B}" || $0 == "\u{FEFF}" }
    }

    private var panel: AXUIElement? {
        guard let panel = find(kAXGroupRole, "Huddle thread", in: window) else { return nil }
        // The part of the list with the message box names the thread it belongs to.
        return reader.first(under: panel) { $0.domID.hasSuffix("-huddle_threads_input") }
    }

    private var box: AXUIElement? {
        panel.flatMap { reader.first(under: $0) { $0.role == kAXTextAreaRole } }
    }

    /// The Send button, once Slack has noticed that there is something to send.
    private var send: AXUIElement? {
        guard let button = panel.flatMap({ find(kAXButtonRole, "Send now", in: $0) }) else { return nil }
        return attribute(button, kAXEnabledAttribute) as? Bool == true ? button : nil
    }

    /// Whether "Also send to #channel" is ticked.
    private var goesToChannel: Bool {
        let box = panel.flatMap { reader.first(under: $0) { $0.domID.contains("broadcast_checkbox") } }
        return box.map { (attribute($0, kAXValueAttribute) as? NSNumber)?.boolValue != false } ?? false
    }

    private func close() {
        // Someone may have begun to type there.
        guard let box, let typed = value(box), Self.words(typed).isEmpty else { return }
        if let hide = find(kAXButtonRole, "Hide thread", in: window) { AXUIElementPerformAction(hide, kAXPressAction as CFString) }
    }

    private func clear(_ box: AXUIElement) {
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, "" as CFString)
    }

    private func find(_ role: String, _ title: String, in root: AXUIElement) -> AXUIElement? {
        reader.first(under: root) { $0.role == role && $0.title == title }
    }

    private func value(_ element: AXUIElement) -> String? { attribute(element, kAXValueAttribute) as? String }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func wait(_ seconds: TimeInterval, until isDone: () -> Bool) -> Bool {
        let end = min(deadline, Date().addingTimeInterval(seconds))
        while !isDone() {
            guard Date() < end else { return false }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return true
    }
}
