// ABOUTME: Reads another app's Accessibility tree: the windows, their titles and the elements in them.
// ABOUTME: Used to find call windows and, in meetcap, who is speaking in them.

import ApplicationServices
import Foundation

/// One element of an app's Accessibility tree, reduced to the attributes that can name a participant or mark the
/// active speaker. In Electron apps `AXDOMClassList` carries the CSS classes.
package struct AXNode {
    package let depth: Int
    package let role: String
    /// Non-empty attributes by name (`AXReader.labels`).
    package let attributes: [String: String]

    package init(depth: Int, role: String, attributes: [String: String]) {
        (self.depth, self.role, self.attributes) = (depth, role, attributes)
    }

    package var title: String { attributes[kAXTitleAttribute] ?? "" }
    package var domID: String { attributes["AXDOMIdentifier"] ?? "" }
    package func hasClass(_ name: String) -> Bool {
        (attributes["AXDOMClassList"] ?? "").split(separator: " ").contains { $0 == name }
    }
    package var line: String {
        let pairs = AXReader.labels.compactMap { name in
            attributes[name].map { "\(name.dropFirst(2))=\"\($0.replacingOccurrences(of: "\n", with: "\\n"))\"" }
        }
        return String(repeating: "  ", count: depth) + ([role] + pairs).joined(separator: " ")
    }
}

/// Reads another app's Accessibility tree. The caller needs the Accessibility permission.
package struct AXReader {
    package static let labels = [
        kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute,
        kAXIdentifierAttribute, "AXDOMIdentifier", "AXDOMClassList",
    ]
    private static let fetched = [kAXRoleAttribute] + labels + [kAXChildrenAttribute]

    package let app: AXUIElement

    package init(pid: pid_t) {
        app = AXUIElementCreateApplication(pid)
        // A busy app answers late; without a limit each call could block for 6 s. A limit on an element covers only
        // that one, and a limit on the system-wide element covers all.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
    }

    /// Chromium builds its web tree only when assistive technology asks. Returns whether it was already on.
    /// Electron may report an error for this attribute and still honor it, so the result code is not used.
    package func setManualAccessibility(_ on: Bool) -> Bool {
        var old: CFTypeRef?
        AXUIElementCopyAttributeValue(app, "AXManualAccessibility" as CFString, &old)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, on as CFBoolean)
        return (old as? Bool) ?? false
    }

    package func windows() -> [AXUIElement] {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        return (value as? [AXUIElement]) ?? []
    }

    package func title(_ element: AXUIElement) -> String {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
        return (value as? String) ?? ""
    }

    /// Every element under `root`, depth first, leaving out subtrees `prune` accepts. Stops at `limit` elements so a
    /// runaway tree cannot hang the tool.
    package func nodes(_ root: AXUIElement, limit: Int = 20_000, prune: (AXNode) -> Bool = { _ in false }) -> [AXNode] {
        var out: [AXNode] = []
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        while let (element, depth) = stack.popLast(), out.count < limit {
            guard let (node, children) = read(element, depth: depth), !prune(node) else { continue }
            out.append(node)
            for child in children.reversed() { stack.append((child, depth + 1)) }
        }
        return out
    }

    /// The first element under `root`, depth first, that `matches` accepts.
    package func first(
        under root: AXUIElement, limit: Int = 20_000, isCancelled: () -> Bool = { false }, where matches: (AXNode) -> Bool
    ) -> AXUIElement? {
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        var seen = 0
        while let (element, depth) = stack.popLast(), seen < limit, !isCancelled() {
            guard let (node, children) = read(element, depth: depth) else { continue }
            if matches(node) { return element }
            seen += 1
            for child in children.reversed() { stack.append((child, depth + 1)) }
        }
        return nil
    }

    private func read(_ element: AXUIElement, depth: Int) -> (AXNode, [AXUIElement])? {
        var values: CFArray?
        // One round trip per element; a missing attribute comes back as an AXValue error in its slot.
        guard AXUIElementCopyMultipleAttributeValues(element, Self.fetched as CFArray, [], &values) == .success,
            let values = values as? [AnyObject], values.count == Self.fetched.count
        else { return nil }
        var attributes: [String: String] = [:]
        for (name, value) in zip(Self.labels, values.dropFirst()) {
            let text: String
            switch value {
            case let s as String: text = s
            case let list as [String]: text = list.joined(separator: " ")
            case let n as NSNumber: text = n.stringValue
            default: continue
            }
            if !text.isEmpty { attributes[name] = text }
        }
        let node = AXNode(depth: depth, role: (values[0] as? String) ?? "?", attributes: attributes)
        return (node, values.last as? [AXUIElement] ?? [])
    }
}
