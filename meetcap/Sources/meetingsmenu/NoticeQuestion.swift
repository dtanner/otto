// ABOUTME: Explains the message that tells the others in a call about the transcription, before the first one is sent.
// ABOUTME: The answer goes to the config file through `otto notice`, where meetcap reads it.

import AppKit
import Calls

@MainActor
enum NoticeQuestion {
    /// Asks once. Not with a config file that can't be read, which `otto` would not write to either.
    static func askIfNeeded() {
        guard let settings = StartMeeting.notice(), settings.isOn == nil else { return }
        let alert = alert(text: settings.text)
        // In front, but without the keyboard: a Return meant for the app in use must not answer.
        alert.window.level = .floating
        set(alert.runModal() == .alertFirstButtonReturn)
    }

    static func alert(text: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Tell the others when Otto transcribes a call?"
        alert.informativeText = """
            Nobody else in a call can see that Otto is there. In a Slack huddle, Otto can post this in the huddle's thread, \
            under your name, once someone else is in it:

            "\(text)"

            If you end the meeting while the huddle goes on, it posts: "\(noticeOfEnd)"

            In Teams, and when it can't post, Otto asks you to say it out loud. You can turn this off in the menu, and \
            change the text in the config file.
            """
        alert.addButton(withTitle: "Tell the Others").keyEquivalent = ""
        alert.addButton(withTitle: "Don't Tell")
        return alert
    }

    static func set(_ isOn: Bool) {
        StartMeeting.run(["notice", isOn ? "on" : "off"]) { problem in
            if let problem { NSAlert.show("Could not save the setting", problem) }
        }
    }
}
