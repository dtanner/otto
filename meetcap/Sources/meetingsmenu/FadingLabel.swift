// ABOUTME: A short message over a window's content, such as "Copied", that fades out by itself.
// ABOUTME: It confirms something the user did that otherwise shows no result.

import AppKit

final class FadingLabel: NSVisualEffectView {
    let label = NSTextField(labelWithString: "")
    private var fade: DispatchWorkItem?

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        alphaValue = 0
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 7), label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Lets clicks through to what it covers, also while it can't be seen.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String, for seconds: TimeInterval = 1.2) {
        label.stringValue = text
        fade?.cancel()
        // A plain change would lose to a fade that is still going on.
        animate(to: 1, in: 0.1)
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [.announcement: text])
        let fade = DispatchWorkItem { [weak self] in self?.animate(to: 0, in: 0.5) }
        self.fade = fade
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: fade)
    }

    private func animate(to alpha: CGFloat, in seconds: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            animator().alphaValue = alpha
        }
    }
}
