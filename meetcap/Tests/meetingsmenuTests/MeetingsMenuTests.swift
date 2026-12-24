import AppKit
import Foundation
import Testing

@testable import meetingsmenu

private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("meetings-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func add(_ name: String, to root: URL, info: String? = #"{"purpose": "A purpose"}"#, summary: String? = "# Hi") throws {
    let folder = root.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try info?.write(to: folder.appendingPathComponent("meeting.json"), atomically: true, encoding: .utf8)
    try summary?.write(to: folder.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
}

@Test func listsMeetingsWithSomethingToReadNewestFirst() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try add("2026-12-11-0900-old", to: root)
    try add("2026-12-13-1928-new", to: root, info: #"{"purpose": "Sprint\n planning"}"#)
    try add("2026-12-13-0800-no-purpose", to: root, info: "{}")
    try add("2026-12-14-0800-running", to: root, summary: nil)
    try add("2026-12-14-0900-empty", to: root, summary: "")
    try add("2026-12-14-1000-hand-made", to: root, info: nil)
    try add("trigger-test", to: root)

    let meetings = Meeting.recent(in: root, limit: 10)
    #expect(meetings.map(\.title) == ["Sprint planning", "no purpose", "A purpose"])
    #expect(Calendar(identifier: .gregorian).dateComponents([.day, .hour, .minute], from: meetings[0].start)
        == DateComponents(day: 13, hour: 19, minute: 28))
    #expect(Meeting.recent(in: root, limit: 1).count == 1)
    #expect(Meeting.recent(in: root.appendingPathComponent("missing"), limit: 10).isEmpty)
}

@Test func meetingsStartedFromTheMenuAreListedByTheirSummary() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let info = #"{"purpose": "Billing", "unnamed": true}"#
    try add("2026-12-14-0900-billing", to: root, info: info, summary: "\n# Billing: backfill plan\n\nText")
    try add("2026-12-13-0900-billing", to: root, info: info, summary: "No heading")
    try add("2026-12-12-0900-named", to: root, summary: "# Heading")
    #expect(Meeting.recent(in: root, limit: 10).map(\.title) == ["Billing: backfill plan", "Billing", "A purpose"])
}

@Test func readsFoldersAndWhetherAMeetingRuns() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("config.json")
    #expect(StartMeeting.folders(in: file) == [])
    try #"{"retentionDays": 3, "folders": [{"name": "B", "path": "~/b"}, {"name": "A", "path": "~/a"}]}"#
        .write(to: file, atomically: true, encoding: .utf8)
    #expect(StartMeeting.folders(in: file) == [SavedFolder(name: "B", path: "~/b"), SavedFolder(name: "A", path: "~/a")])
    try "{ nope".write(to: file, atomically: true, encoding: .utf8)
    #expect(StartMeeting.folders(in: file) == nil)
}

@Test func findsTheMeetingsFolderLikeMeet() throws {
    let dir = try makeRoot()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("config.json")
    let home = FileManager.default.homeDirectoryForCurrentUser
    #expect(Meeting.root(environment: [:], configFile: file).path == home.appendingPathComponent("Meetings").path)
    for (text, path) in [(#"{"meetingsDir": "~/Documents/Meetings"}"#, home.appendingPathComponent("Documents/Meetings").path),
                         (#"{"meetingsDir": "/tmp/m"}"#, "/tmp/m"),
                         (#"{"meetingsDir": "relative"}"#, home.appendingPathComponent("Meetings").path),
                         ("{ nope", home.appendingPathComponent("Meetings").path)] {
        try text.write(to: file, atomically: true, encoding: .utf8)
        #expect(Meeting.root(environment: [:], configFile: file).path == path)
    }
    #expect(Meeting.root(environment: ["MEET_ROOT": "/tmp/test"], configFile: file).path == "/tmp/test")
}

@MainActor @Test func keepsAFolderOnlyWhenAsked() {
    let view = KeepFolderView()
    let folder = URL(fileURLWithPath: "/code/billing")
    view.field.stringValue = "Billing"
    #expect(view.name(for: folder) == nil)
    view.keep.performClick(nil)
    #expect(view.field.isEnabled)
    #expect(view.name(for: folder) == "Billing")
    view.field.stringValue = "  "
    #expect(view.name(for: folder) == "billing")
}

@Test func rendersWhatSummariesUse() {
    let html = SummaryPage.html(markdown: """
        # Title
        ## Action items
        - **Dan**: call `x < y`
        - [ ] open
        - [x] done

        | Who | What |
        |---|---|
        | Priya | "Backfill" |

        [docs](https://example.com/?a=1&b=2)
        """)
    for part in ["<h1>Title</h1>", "<h2>Action items</h2>", "<li><strong>Dan</strong>: call <code>x &lt; y</code></li>",
                 "☐ open", "☑ done", "<th>Who</th>", "<td>&quot;Backfill&quot;</td>",
                 "<a href=\"https://example.com/?a=1&amp;b=2\">docs</a>"] {
        #expect(html.contains(part), "missing \(part)")
    }
}

@Test func nothingFromTheCallRunsOrLoads() {
    let html = SummaryPage.html(markdown: """
        <script>alert(1)</script>

        Hi <img src="https://example.com/a.png"> ![pic](https://example.com/b.png)
        [run](javascript:alert(1)) [file](file:///etc/passwd)
        """)
    #expect(html.contains("&lt;script&gt;"))
    for part in ["<script", "<img", "b.png", "href="] { #expect(!html.contains(part), "found \(part)") }
}

@MainActor @Test func menuListsMeetings() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try add("2026-12-11-0900-old", to: root)
    let menu = NSMenu()
    let controller = MenuController()
    controller.fill(menu, with: Meeting.recent(in: root, limit: 10), folders: [SavedFolder(name: "Billing", path: "~/b")], recent: [], active: nil)
    #expect(menu.items.map(\.title) == [
        "Start Meeting", "Record Calls Automatically", "Tell Others in Calls", "", "Recent meetings", "A purpose",
        "", "Open Meetings Folder", "Open Config File",
        "", "Start at Login", "Quit",
    ])
    #expect(menu.items[0].submenu?.items.map(\.title) == [
        "No Folder", "", "Billing", "", "Choose Folder…", "Remove Folder",
    ])
    controller.fill(menu, with: [], folders: [], recent: [], active: nil)
    #expect(menu.items[0].submenu?.items.map(\.title) == ["No Folder", "", "Choose Folder…"])
    let recent = ["/code/notes", "/code/app", "/old/app", "/x/billing"].map { URL(fileURLWithPath: $0) }
    controller.fill(menu, with: [], folders: [SavedFolder(name: "Billing", path: "~/b")], recent: recent, active: nil)
    #expect(menu.items[0].submenu?.items.map(\.title) == [
        "No Folder", "", "Billing", "", "Recent", "notes", "code/app", "old/app", "x/billing", "", "Choose Folder…", "Remove Folder",
    ])
    #expect(menu.items[0].submenu?.items[5].representedObject as? String == "/code/notes")
    controller.fill(menu, with: [], folders: [], recent: [recent[0]], active: nil)
    #expect(menu.items[0].submenu?.items.map(\.title) == ["No Folder", "", "Recent", "notes", "", "Choose Folder…"])
    controller.fill(menu, with: [], folders: nil, recent: [], active: nil)
    #expect(menu.items[0].submenu?.items[2].title == "The config file has an error")
    controller.fill(menu, with: [], folders: [], recent: [], active: Meeting.recent(in: root, limit: 1).first)
    #expect(menu.items.map(\.title).prefix(6) == [
        "Active Meeting", "End Meeting…", "Record Calls Automatically", "Tell Others in Calls", "", "No meetings yet",
    ])
    #expect(menu.items[0].submenu == nil)
    #expect(menu.items[0].subtitle == "A purpose")
    #expect((menu.items[0].representedObject as? Meeting)?.title == "A purpose")
    #expect(menu.items[1].action != nil)
    #expect(MenuController.shortened(String(repeating: "a", count: 80)).count == 50)
}

@Test func readsWhetherToTellTheOthers() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let missing = try #require(StartMeeting.notice(in: file))
    #expect(missing.isOn == nil && missing.text.contains("Otto"))
    try Data(#"{"callNotice": false, "callNoticeText": "Hi"}"#.utf8).write(to: file)
    let read = try #require(StartMeeting.notice(in: file))
    #expect(read.isOn == false && read.text == "Hi")
    try Data("{".utf8).write(to: file)
    #expect(StartMeeting.notice(in: file) == nil)
}

@MainActor @Test func theQuestionShowsTheTextThatIsSent() {
    let alert = NoticeQuestion.alert(text: "My own text")
    #expect(alert.informativeText.contains("\"My own text\""))
    #expect(alert.buttons.map(\.title) == ["Tell the Others", "Don't Tell"])
    #expect(alert.buttons.allSatisfy { $0.keyEquivalent != "\r" })
}
