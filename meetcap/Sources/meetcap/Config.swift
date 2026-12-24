import Calls
import Foundation

/// `~/.config/otto/config.json`. Every key is optional; a missing file means all defaults.
struct Config: Codable, Equatable {
    /// A folder you often have meetings about.
    struct Folder: Codable, Equatable {
        var name: String
        var path: String
    }

    /// Your name, as the speaker of the mic lines. Defaults to the first name of the macOS account.
    var userName = NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me"
    /// Other names of the same people, for `otto list --with`, `otto items --mine` and `--owner` (used by `otto`):
    /// `{"Ted": ["Ted Naleid", "Teddy"]}`. A first name already matches the full name.
    var aliases: [String: [String]] = [:]
    var wakePhrases = ["Hey Otto"]
    /// Modifiers and a key joined by `+`: `ctrl+opt+o`, `cmd+shift+space`, `f13`.
    var hotkey = "ctrl+opt+o"
    /// Bundle IDs (helpers included) or executable names of the call apps.
    var callApps = ["com.microsoft.teams2", slackBundleID]
    /// Whether to tell the others in a call that it is transcribed. Nil until the user was asked, and nothing is sent.
    var callNotice: Bool?
    var callNoticeText = standardNotice
    /// Minutes between notes ticks; 0 turns them off.
    var notesIntervalMinutes = 10.0
    /// Reminders that ask whether to end the meeting; 0 turns one off. Minutes after the call app let go of the mic,
    /// minutes without a transcript line, and hours of recording (then every hour).
    var callEndedReminderMinutes = 2.0
    var quietReminderMinutes = 15.0
    var longMeetingReminderHours = 3.0
    /// Where `otto` makes the meeting folders, and where the menu bar app looks for them. `~` is the home folder.
    var meetingsDir = "~/Meetings"
    /// Days to keep transcript.txt, asks.txt and meetcap.log (used by `otto`).
    var retentionDays = 7
    /// Model of the meeting session (used by `otto`).
    var defaultModel = "claude-opus-5-5"
    /// Folders the meeting session may read without asking (used by `otto`).
    var codeDirs = ["~/code"]
    /// Listed under Start Meeting in the menu bar app, and found by name by `otto start --folder`.
    var folders: [Folder] = []
    /// The command that opens a terminal tab for a meeting started from the menu (used by `otto open`). `{script}` is
    /// the script to run in it, `{folder}` the meeting's folder, `{name}` its name.
    var terminal = ["open", "-a", "Terminal", "{script}"]
    /// Whether the menu bar app opens the meeting window when a meeting starts recording.
    var showMeetingWindow = true
    /// 1-based mic channel.
    var micChannel = 1

    static let url: URL = {
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        moveOldFolder(config.appendingPathComponent("meeting-assistant"), to: config.appendingPathComponent("otto"))
        return config.appendingPathComponent("otto/config.json")
    }()

    /// The folder was `~/.config/meeting-assistant` until version 0.6.0; the first run after it moves the folder, or a
    /// link to it, as it is. The menu bar app does the same.
    static func moveOldFolder(_ old: URL, to new: URL) {
        let files = FileManager.default
        guard (try? files.attributesOfItem(atPath: old.path)) != nil, (try? files.attributesOfItem(atPath: new.path)) == nil
        else { return }
        try? files.moveItem(at: old, to: new)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try c.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        let d = Config()
        userName = try value(.userName, d.userName)
        aliases = try value(.aliases, d.aliases)
        wakePhrases = try value(.wakePhrases, d.wakePhrases)
        hotkey = try value(.hotkey, d.hotkey)
        callApps = try value(.callApps, d.callApps)
        callNotice = try c.decodeIfPresent(Bool.self, forKey: .callNotice)
        callNoticeText = try value(.callNoticeText, d.callNoticeText)
        notesIntervalMinutes = try value(.notesIntervalMinutes, d.notesIntervalMinutes)
        callEndedReminderMinutes = try value(.callEndedReminderMinutes, d.callEndedReminderMinutes)
        quietReminderMinutes = try value(.quietReminderMinutes, d.quietReminderMinutes)
        longMeetingReminderHours = try value(.longMeetingReminderHours, d.longMeetingReminderHours)
        meetingsDir = try value(.meetingsDir, d.meetingsDir)
        retentionDays = try value(.retentionDays, d.retentionDays)
        defaultModel = try value(.defaultModel, d.defaultModel)
        codeDirs = try value(.codeDirs, d.codeDirs)
        folders = try value(.folders, d.folders)
        terminal = try value(.terminal, d.terminal)
        showMeetingWindow = try value(.showMeetingWindow, d.showMeetingWindow)
        micChannel = try value(.micChannel, d.micChannel)
    }

    static func load(from url: URL = Config.url) throws -> Config {
        guard FileManager.default.fileExists(atPath: url.path) else { return Config() }
        let config: Config
        do {
            config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
        } catch {
            throw MeetcapError("cannot read \(url.path): \(error)")
        }
        guard !config.userName.trimmingCharacters(in: .whitespaces).isEmpty,
              config.userName.rangeOfCharacter(from: CharacterSet(charactersIn: ":").union(.newlines)) == nil
        else { throw MeetcapError("\(url.path): userName is empty or has a colon or line break") }
        guard !config.callNoticeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw MeetcapError("\(url.path): callNoticeText is empty; set callNotice to false to send none") }
        guard config.notesIntervalMinutes >= 0 else { throw MeetcapError("\(url.path): notesIntervalMinutes is negative") }
        guard min(config.callEndedReminderMinutes, config.quietReminderMinutes, config.longMeetingReminderHours) >= 0
        else { throw MeetcapError("\(url.path): a reminder time is negative") }
        let names = config.folders.map { $0.name.lowercased() }
        guard Set(names).count == names.count, !names.contains(""), !config.folders.contains(where: \.path.isEmpty)
        else { throw MeetcapError("\(url.path): every folder needs a name of its own and a path") }
        guard config.terminal.first?.isEmpty == false, config.terminal.contains(where: { $0.contains("{script}") })
        else { throw MeetcapError("\(url.path): terminal has no {script}") }
        guard config.meetingsDir == "~" || config.meetingsDir.hasPrefix("~/") || config.meetingsDir.hasPrefix("/")
        else { throw MeetcapError("\(url.path): meetingsDir is not a full path; start it with / or ~/") }
        guard config.micChannel >= 1 else { throw MeetcapError("\(url.path): micChannel starts at 1") }
        return config
    }
}
