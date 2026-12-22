// ABOUTME: Shows a transcript that may still be growing, and lets the user click a speaker to name them.
// ABOUTME: Only what changed is replaced, so a selection and the scroll position survive new lines.

import AppKit

final class TranscriptView: NSScrollView, NSTextViewDelegate {
    /// What is drawn for one line. Two equal ones look the same, so the first difference is where to redraw from.
    private struct Entry: Equatable {
        var line: Transcript.Line
        var name: String
        var startsTurn: Bool
    }

    let text = NSTextView()
    /// Gets the speaker as in the file, such as "Speaker 2".
    var onSpeaker: ((String) -> Void)?
    private var shown: [(entry: Entry, length: Int)] = []
    private var follow = false
    /// Before its first layout the view has no height, and nobody has scrolled it.
    private var atEnd: Bool { contentSize.height <= 0 || documentVisibleRect.maxY >= text.frame.maxY - 40 }

    init() {
        super.init(frame: .zero)
        hasVerticalScroller = true
        text.isEditable = false
        text.isRichText = true
        text.textContainerInset = NSSize(width: 28, height: 20)
        text.backgroundColor = .textBackgroundColor
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        text.delegate = self
        documentView = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A new width wraps the lines anew, which would leave the end out of view.
    override func setFrameSize(_ size: NSSize) {
        let stay = follow && atEnd
        super.setFrameSize(size)
        if stay { text.scrollToEndOfDocument(nil) }
    }

    /// `follow` keeps the newest line in view, unless the user scrolled up to read.
    func show(_ transcript: Transcript, names: [String: String], follow: Bool) {
        self.follow = follow
        var entries: [Entry] = []
        for line in transcript.lines {
            entries.append(Entry(line: line, name: names[line.speaker] ?? line.speaker,
                                 startsTurn: entries.last?.line.speaker != line.speaker))
        }
        let same = zip(shown, entries).prefix { $0.entry == $1 }.count
        guard same < shown.count || same < entries.count, let storage = text.textStorage else { return }
        let stay = follow && atEnd
        let start = shown[..<same].reduce(0) { $0 + $1.length }
        let added = NSMutableAttributedString()
        shown.removeSubrange(same...)
        for entry in entries[same...] {
            let piece = Self.draw(entry)
            shown.append((entry, piece.length))
            added.append(piece)
        }
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: added)
        if stay { text.scrollToEndOfDocument(nil) }
    }

    private static func draw(_ entry: Entry) -> NSAttributedString {
        let out = NSMutableAttributedString()
        if entry.startsTurn {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = 12
            style.paragraphSpacing = 2
            var name: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor,
                .paragraphStyle: style,
            ]
            if Transcript.canRename(entry.line.speaker) {
                name[.link] = entry.line.speaker
                name[.foregroundColor] = NSColor.controlAccentColor
                name[.toolTip] = "Click to name this speaker"
            }
            out.append(NSAttributedString(string: entry.name, attributes: name))
            out.append(NSAttributedString(string: "  \(entry.line.clock)\n", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ]))
        }
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 4
        style.lineSpacing = 2
        out.append(NSAttributedString(string: entry.line.text + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ]))
        return out
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let speaker = link as? String { onSpeaker?(speaker) }
        return true
    }
}
