import Calls
import Foundation

/// A folder the user often has meetings about. `otto` expands a `~` in the path.
struct SavedFolder: Decodable, Equatable {
    var name: String
    var path: String
}

/// The meeting being recorded now.
struct Recording: Equatable {
    var folder: URL
    var start: Date
}

/// What the menu needs: the settings it uses from the config file, the meeting being recorded, and a way to run `otto`.
enum StartMeeting {
    static let configFile: URL = {
        // `~/.config/meeting-assistant` until version 0.6.0. Moved as meetcap's Config.moveOldFolder does.
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        let old = config.appendingPathComponent("meeting-assistant"), new = config.appendingPathComponent("otto")
        let files = FileManager.default
        if (try? files.attributesOfItem(atPath: old.path)) != nil, (try? files.attributesOfItem(atPath: new.path)) == nil {
            try? files.moveItem(at: old, to: new)
        }
        return new.appendingPathComponent("config.json")
    }()

    /// The saved folders in the order of the file; none without a file, nil if it can't be read.
    static func folders(in file: URL = configFile) -> [SavedFolder]? {
        struct Config: Decodable { var folders: [SavedFolder]? }
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let data = try? Data(contentsOf: file), let config = try? JSONDecoder().decode(Config.self, from: data)
        else { return nil }
        return config.folders ?? []
    }

    /// Whether to open the meeting window when a recording starts. On, unless the config file turns it off.
    static func showsWindow(in file: URL = configFile) -> Bool {
        struct Config: Decodable { var showMeetingWindow: Bool? }
        let config = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
        return config?.showMeetingWindow ?? true
    }

    /// Whether to tell the others in a call that it is transcribed, nil until the user was asked, and with which text.
    /// Nil altogether if the file can't be read.
    static func notice(in file: URL = configFile) -> (isOn: Bool?, text: String)? {
        struct Config: Decodable { var callNotice: Bool?, callNoticeText: String? }
        guard FileManager.default.fileExists(atPath: file.path) else { return (nil, standardNotice) }
        guard let data = try? Data(contentsOf: file), let config = try? JSONDecoder().decode(Config.self, from: data)
        else { return nil }
        return (config.callNotice, config.callNoticeText ?? standardNotice)
    }

    /// The apps whose calls Otto knows, as in meetcap's Config.
    static func callApps(in file: URL = configFile) -> [String] {
        struct Config: Decodable { var callApps: [String]? }
        let config = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
        return config?.callApps ?? CallWatcher.sources.map(\.bundleID)
    }

    static let bootTime: Date = {
        var time = timeval(), size = MemoryLayout<timeval>.stride
        sysctlbyname("kern.boottime", &time, &size, nil, 0)
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec))
    }()

    /// Nil if no meeting is being recorded. The same check as `otto`: the last meeting's meetcap is alive, and wrote its
    /// pid since the Mac started, since after a power loss the pid may be another program's.
    static func recording(in root: URL = Meeting.root, bootTime: Date = bootTime) -> Recording? {
        func text(_ file: URL) -> String? {
            (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let folder = text(root.appendingPathComponent(".current")) else { return nil }
        let file = URL(fileURLWithPath: folder).appendingPathComponent("meetcap.pid")
        guard let pid = text(file).flatMap(pid_t.init), pid > 0, kill(pid, 0) == 0,
              let written = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date,
              written > bootTime
        else { return nil }
        return Recording(folder: URL(fileURLWithPath: folder, isDirectory: true), start: written)
    }

    /// `otto` in the "Otto.app" around this one.
    static let meet = Bundle.main.bundleURL
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/otto/otto")

    /// Runs `otto`, about the meeting in `folder` if given, else the last one started. `done` gets what it printed if it
    /// ended with an error, else nil.
    static func run(_ arguments: [String], folder: URL? = nil, done: @escaping @MainActor (String?) -> Void) {
        let process = Process()
        process.executableURL = meet
        process.arguments = arguments
        // An app gets a bare PATH, without Homebrew's python3 and the folder Claude Code installs itself in.
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        if let folder { environment["MEET_DIR"] = folder.path }
        process.environment = environment
        let errors = Pipe()
        process.standardError = errors
        process.terminationHandler = { process in
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let problem = process.terminationStatus == 0 ? nil : text.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in done(problem) }
        }
        do {
            try process.run()
        } catch {
            let text = error.localizedDescription
            Task { @MainActor in done(text) }
        }
    }
}
