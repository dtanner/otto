// ABOUTME: The window of one meeting: its live transcript while it is recorded, and afterward its summary, transcript
// ABOUTME: and notes. It ends or deletes the meeting, names speakers, has a summary written, and starts Claude sessions.

import AppKit
import WebKit

final class MeetingWindow: NSWindowController, NSWindowDelegate {
    private static let page = NSToolbarItem.Identifier("page")
    private static let end = NSToolbarItem.Identifier("end")
    private static let session = NSToolbarItem.Identifier("session")
    private static let copy = NSToolbarItem.Identifier("copy")
    private static let reveal = NSToolbarItem.Identifier("reveal")
    private static let delete = NSToolbarItem.Identifier("delete")
    private static let frameName = "Meeting"

    private(set) var meeting: Meeting
    /// Whether the menu bar app is having the summary written now.
    var isWriting = false { didSet { refresh() } }
    var onEnd: (() -> Void)?
    var onSummarize: (() -> Void)?
    var onDelete: (() -> Void)?
    /// Gets the speaker, such as "Speaker 2", and the name.
    var onRename: ((String, String) -> Void)?
    /// Gets the folder for a Claude session about the meeting: a path, the name of a saved folder, or nil for none.
    var onSession: ((String?) -> Void)?

    private lazy var folders = FolderMenu(question: "Which folder should Claude work in?", verb: "Start Session") { [weak self] in
        self?.onSession?($0)
    }

    /// When the recording of a meeting began, nil if it isn't being recorded.
    private let recordingStart: (Meeting) -> Date?
    private var recording = false
    private var canDelete: Bool { !recording && !isWriting && !meeting.isInUse() }
    private(set) var pages: [Meeting.Page] = []
    private(set) var shownPage = Meeting.Page.summary
    private let tabs = NSSegmentedControl(labels: [], trackingMode: .selectOne, target: nil, action: nil)
    private let web: WKWebView
    let transcript = TranscriptView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let summarize = NSButton(title: "Summarize", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let notice: NSStackView
    let confirmation = FadingLabel()
    /// What the shown page has, for the clipboard.
    private var content = ""
    private var shownMarkdown: String?
    private var speakers = Speakers(nil)
    /// The transcript file as last read. Reading its lines takes long enough in a long meeting to do it only after a change.
    private var transcriptText = ""
    private var lines = Transcript("")
    private var timer: Timer?

    init(meeting: Meeting, recordingStart: @escaping (Meeting) -> Date? = { meeting in
        StartMeeting.recording().flatMap { $0.folder.lastPathComponent == meeting.id ? $0.start : nil }
    }) {
        self.meeting = meeting
        self.recordingStart = recordingStart
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: configuration)
        notice = NSStackView(views: [spinner, message, summarize])

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.contentMinSize = NSSize(width: 420, height: 300)
        window.isReleasedWhenClosed = false
        super.init(window: window)

        web.navigationDelegate = self
        web.underPageBackgroundColor = .textBackgroundColor
        transcript.onSpeaker = { [weak self] in self?.askName(of: $0) }
        tabs.target = self
        tabs.action = #selector(pickPage)
        window.contentView = layOut()
        // AppKit gives toolbars with the same identifier the same items, but only a recording has the End Meeting button.
        let toolbar = NSToolbar(identifier: "meeting-\(UUID().uuidString)")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        if !window.setFrameUsingName(Self.frameName) { window.center() }
        window.delegate = self

        refresh()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func layOut() -> NSView {
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.isSelectable = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        summarize.target = self
        summarize.action = #selector(writeSummary)
        summarize.controlSize = .large
        notice.orientation = .vertical
        notice.spacing = 14
        let content = NSView()
        for view in [web, transcript, notice, confirmation] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        for view in [web, transcript] {
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor), view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                view.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor), view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            notice.centerXAnchor.constraint(equalTo: content.centerXAnchor), notice.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            confirmation.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            confirmation.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 12),
        ])
        return content
    }

    // MARK: - Content

    /// Reads the meeting's files again, which is how the window follows a recording, an ending and an edit.
    func refresh() {
        meeting = Meeting(folder: meeting.folder) ?? meeting
        let wasRecording = recording
        let since = recordingStart(meeting)
        recording = since != nil
        window?.title = meeting.title
        window?.subtitle = meeting.status(recordingSince: since)
        let pages = meeting.pages(recording: recording)
        if pages != self.pages {
            self.pages = pages
            if !pages.contains(shownPage) { shownPage = pages[0] }
            tabs.segmentCount = pages.count
            for (index, page) in pages.enumerated() { tabs.setLabel(page.rawValue, forSegment: index) }
            tabs.selectedSegment = pages.firstIndex(of: shownPage) ?? 0
            tabs.sizeToFit()
        }
        if recording != wasRecording { updateEndButton() }
        window?.toolbar?.items.first { $0.itemIdentifier == Self.delete }?.isEnabled = canDelete
        showPage()
    }

    @objc private func pickPage() { show(pages[tabs.selectedSegment]) }

    func show(_ page: Meeting.Page) {
        guard let index = pages.firstIndex(of: page) else { return }
        tabs.selectedSegment = index
        shownPage = page
        showPage()
    }

    private func showPage() {
        switch shownPage {
        case .transcript: showTranscript()
        case .summary:
            switch meeting.summaryState(isWriting: isWriting) {
            case .written: showMarkdown(meeting.summary)
            case .beingWritten: showNotice("Claude is writing the summary…", working: true)
            case .missing: showNotice("This meeting has no summary yet.", offer: true)
            case .nothingSaid: showNotice("Nothing was said, so there is no summary.")
            }
        case .notes: showMarkdown(meeting.notes)
        }
    }

    private func showTranscript() {
        let text = (try? String(contentsOf: meeting.transcript, encoding: .utf8)) ?? ""
        if text != transcriptText {
            transcriptText = text
            lines = Transcript(text)
        }
        speakers = Speakers(try? Data(contentsOf: meeting.speakers))
        guard !lines.lines.isEmpty else {
            return showNotice(recording ? "Listening. What is said shows up here." : "Nothing was said.")
        }
        content = lines.text(names: speakers.shownNames)
        reveal(transcript)
        transcript.show(lines, names: speakers.shownNames, follow: recording)
    }

    private func showMarkdown(_ file: URL) {
        let markdown: String
        do {
            markdown = try String(contentsOf: file, encoding: .utf8)
            content = markdown
        } catch {
            markdown = "Cannot read this file: \(error.localizedDescription)"
            content = ""
        }
        reveal(web)
        // Loading the same page again would lose the scroll position.
        guard markdown != shownMarkdown else { return }
        shownMarkdown = markdown
        web.loadHTMLString(SummaryPage.html(markdown: markdown), baseURL: nil)
    }

    private func showNotice(_ text: String, offer: Bool = false, working: Bool = false) {
        content = ""
        message.stringValue = text
        summarize.isHidden = !offer
        if working { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        reveal(notice)
    }

    private func reveal(_ view: NSView) {
        for other in [web, transcript, notice] { other.isHidden = other !== view }
    }

    // MARK: - Actions

    @objc private func endMeeting() { onEnd?() }

    @objc private func writeSummary() { onSummarize?() }

    @objc private func askToDelete() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Delete this meeting?"
        alert.informativeText = "Its transcript, summary and notes move to the Trash. "
            + "Recaps that quote it, the status of its items and Claude Code's own record of what Claude read are not deleted."
        alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            // A summary may have been started while the question was open.
            refresh()
            if canDelete { onDelete?() } else { confirmation.show("Not deleted: the meeting is in use") }
        }
    }

    private func askName(of speaker: String) {
        guard let window else { return }
        let field = NSComboBox(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        field.addItems(withObjectValues: speakers.participants)
        field.stringValue = speakers.names[speaker] ?? ""
        field.placeholderString = "Name"
        let alert = NSAlert()
        alert.messageText = "Who is \(speaker)?"
        alert.informativeText = "The name is used for everything this speaker says in this meeting."
        alert.accessoryView = field
        alert.addButton(withTitle: "Name Speaker")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] answer in
            let name = field.stringValue.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard answer == .alertFirstButtonReturn, !name.isEmpty else { return }
            self?.onRename?(speaker, name)
        }
    }

    @objc private func copyPage() { copyShownPage(to: .general) }

    func copyShownPage(to clipboard: NSPasteboard) {
        guard !content.isEmpty else { return confirmation.show("Nothing to copy") }
        clipboard.clearContents()
        confirmation.show(clipboard.setString(content, forType: .string) ? "\(shownPage.rawValue) copied" : "Could not copy")
    }

    @objc private func showInFinder() {
        let file = switch shownPage {
        case .transcript: meeting.transcript
        case .summary: meeting.summary
        case .notes: meeting.notes
        }
        NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: file.path) ? file : meeting.folder])
    }

    // MARK: - Window and toolbar

    // By hand rather than with an autosave name, which only one open window could have.
    func windowDidMove(_ notification: Notification) { window?.saveFrame(usingName: Self.frameName) }
    func windowDidEndLiveResize(_ notification: Notification) { window?.saveFrame(usingName: Self.frameName) }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    private func updateEndButton() {
        guard let toolbar = window?.toolbar else { return }
        let index = toolbar.items.firstIndex { $0.itemIdentifier == Self.end }
        if recording, index == nil {
            let next = toolbar.items.firstIndex { $0.itemIdentifier == Self.session } ?? toolbar.items.count
            toolbar.insertItem(withItemIdentifier: Self.end, at: next)
        } else if !recording, let index {
            toolbar.removeItem(at: index)
        }
    }
}

extension MeetingWindow: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.page, .flexibleSpace, Self.session, Self.copy, Self.reveal, Self.delete]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [Self.end]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.page:
            item.label = "Page"
            item.view = tabs
        case Self.end:
            let button = NSButton(title: "End Meeting", target: self, action: #selector(endMeeting))
            button.bezelStyle = .toolbar
            // The toolbar draws a plain title in its own gray, even with a tint.
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                .foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            ])
            item.label = "End Meeting"
            item.view = button
        case Self.session:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "Start Claude Session"
            item.toolTip = "Start a Claude session about this meeting"
            item.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: item.label)
            item.menu.delegate = folders
            return item
        case Self.copy: button(item, "Copy This Page", symbol: "doc.on.doc", #selector(copyPage))
        case Self.reveal: button(item, "Show in Finder", symbol: "folder", #selector(showInFinder))
        case Self.delete:
            button(item, "Delete Meeting", symbol: "trash", #selector(askToDelete))
            item.autovalidates = false  // `refresh` turns it on and off
            item.isEnabled = canDelete
        default: return nil
        }
        return item
    }

    private func button(_ item: NSToolbarItem, _ label: String, symbol: String, _ action: Selector) {
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.target = self
        item.action = action
    }
}

extension MeetingWindow: WKNavigationDelegate {
    // Links open in the browser; the window itself never leaves the meeting.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.navigationType != .other else { return .allow }
        if action.navigationType == .linkActivated, let url = action.request.url, SummaryPage.isSafeLink(url) {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }
}
