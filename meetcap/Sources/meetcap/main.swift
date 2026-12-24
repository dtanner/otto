import AppKit
import Calls
import FluidAudio
import Foundation

let usage = """
    usage:
      meetcap transcribe <audio-file> [--model v2|v3|ultra]
      meetcap processes
      meetcap config [--config <path>]
      meetcap download-models [--quick] [--log]
      meetcap huddle [--watch <seconds>]
      meetcap calls [--watch <seconds>]
      meetcap ax-dump <out-dir> [--app <bundle-id>] [--window <title-text>] [--watch <seconds>]
      meetcap listen [--out transcript.txt] [--sources mic,call] [--speaker <name>] [--call-speaker Call]
                     [--call-apps <bundle-id-or-name,...>] [--keep-bleed] [--no-echo-cancel] [--no-diarize] [--no-names] [--input <audio-file> [--diarize]] [--final tdt|eou] [--model v2|v3|ultra] [--eou-debounce <ms>] [--channel <n>] [--meter] [--pid-file <path>] [--no-triggers] [--triggers] [--end-with-call] [--config <path>] [--verbose]

    listen captures the microphone and the call audio of Teams/Slack (a Core Audio process tap; --call-apps
    takes bundle IDs, which also match their helper processes, or executable names) and appends one
    "[HH:MM:SS] <speaker>: text" line per utterance to the --out file. --input plays a file at real-time
    pace through one pipeline labeled --speaker instead. With both sources, WebRTC's echo canceller removes the
    call playing on speakers from the mic, unless --no-echo-cancel. As a backstop, a mic line whose words mostly match call speech from the same moment is dropped, unless --keep-bleed.
    Call audio is diarized (Nemotron 3) into "Speaker 1".."Speaker 8" lines, labeled --call-speaker when no speaker
    is found; --no-diarize keeps one --call-speaker label. --diarize does the same for an --input file. Ctrl-C or SIGTERM stops
    and writes the line in progress. --pid-file holds the process id while listening.

    While diarizing call audio, listen also reads who the Slack huddle or Teams meeting window highlights as speaking (Accessibility
    permission) and writes the names it matches to speakers.json next to --out; --no-names turns this off.

    While capturing the mic, listen writes events for Claude to asks.txt next to --out: an ask after the hotkey (a
    sound plays, and the next thing you say is the instruction) or a wake phrase, and a notes tick every few minutes.
    --no-triggers turns this off; --triggers turns it on for an --input file.

    With triggers on, the app also shows a notification with an End button when the call ended, after a quiet spell and
    in a long meeting. It never ends a meeting unasked, unless --end-with-call: then it shows no reminders, and ends the
    meeting once no call app has used the mic for 3 s.

    Defaults for the hotkey, wake phrases, notes interval, reminders, call apps and mic channel come from
    ~/.config/otto/config.json or the --config file; config prints the settings in effect.

    huddle prints the participants of the open Slack huddle or Teams meeting and, with --watch, who is highlighted as speaking.
    calls prints the call that automatic call recording would record now and, with --watch, each change. It needs the
    Accessibility permission to read the titles of the call apps' windows.
    download-models downloads the speech models that are missing and loads each once. With --quick it does so only if the
    files or the version of Otto changed since the last time. --log writes the progress as listen does.
    ax-dump writes the Accessibility tree of an app's windows (default Slack) to <out-dir>/tree.txt and, with --watch,
    every change to <out-dir>/changes.txt. The files can contain message text.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func parseModel(_ name: String) -> AsrModelVersion {
    switch name {
    case "v2": return .v2
    case "v3": return .v3
    case "ultra": return .ultra
    default: fail("unknown model '\(name)'\n\(usage)")
    }
}

/// Returns the value after `flag`, if present.
func option(_ flag: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: flag) else { return nil }
    guard i + 1 < args.count else { fail("\(flag) needs a value\n\(usage)") }
    return args[i + 1]
}

func transcribe(path: String, version: AsrModelVersion) async throws {
    let url = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: url.path) else { fail("no such file: \(path)") }

    let loadStart = Date()
    let models = try await AsrModels.downloadAndLoad(version: version)
    let asr = AsrManager(config: .default)
    try await asr.loadModels(models)
    let loadSeconds = Date().timeIntervalSince(loadStart)

    let samples = try AudioConverter().resampleAudioFile(url)
    var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
    let start = Date()
    let result = try await asr.transcribe(samples, decoderState: &state)
    let seconds = Date().timeIntervalSince(start)

    print(result.text)
    let audioSeconds = Double(samples.count) / 16_000
    report(String(
        format: "[model load %.1fs, audio %.1fs, transcribe %.2fs, RTFx %.0f]",
        loadSeconds, audioSeconds, seconds, audioSeconds / max(seconds, 0.001)
    ))
}

/// One audio source and its pipeline.
struct Pipeline {
    let listener: Listener
    let frames: AsyncStream<AudioFrame>
    /// Ends the frame stream (live sources); file sources are cancelled instead.
    let stop: (@MainActor () -> Void)?
}

@MainActor
func listen(
    _ options: ListenOptions, sources: Set<String>, callApps: [String], callSpeaker: String, dropBleed: Bool,
    diarize: Bool?, names: Bool, triggers: Config?, endWithCall: Bool, notice: CallNotice?, input: URL?, pidFile: URL?
) async throws {
    let loadStart = Date()
    // `meetcap-app.sh start` takes this pid to stop a start that is interrupted while the models download.
    report("[starting, pid \(getpid())]")
    let setup = SetupProgress()
    // Without the call there is no mute button to follow. It takes a moment to find, so the search starts before the mic.
    let mute = input == nil && sources == ["mic", "call"] && callApps.contains(slackBundleID)
        ? CallMute(.slack, callApps: callApps) : nil
    // Until the meeting runs, a signal ends the program at once, but Slack must be left as it was.
    let interrupts = Interrupts { signal in
        mute?.stop()
        exit(128 + signal)
    }
    mute?.start()
    defer { mute?.stop() }
    let models = SpeechModels(setup: setup, patience: 45)
    let vad = try await models.voiceActivity()
    let asr = options.finalText == .tdt ? try await models.transcriber(options.model) : nil
    let reminders = endWithCall ? nil : triggers.flatMap { ReminderRun(config: $0, callApps: callApps) }
    let (lines, lineFeed) = AsyncStream.makeStream(of: WrittenLine.self, bufferingPolicy: .unbounded)
    let sink = TranscriptSink(writer: try TranscriptWriter(url: options.output), dropBleed: dropBleed) {
        lineFeed.yield($0)
        reminders?.line($0)
    }
    // VAD and TDT keep no per-stream state between calls, so the pipelines share them; the EOU model is stateful.
    func makeListener(speaker: String, source: LineSource, diarizer: CallDiarizer? = nil, namer: SpeakerNamer? = nil) async throws -> Listener {
        let eou = try await models.utterances(debounceMs: options.eouDebounceMs)
        var pipelineOptions = options
        pipelineOptions.speaker = speaker
        return try await Listener(
            options: pipelineOptions, source: source, vad: vad, eou: eou, asr: asr, sink: sink, diarizer: diarizer,
            namer: namer)
    }

    var pipelines: [Pipeline] = []
    var reader: HuddleReader?
    defer { reader?.stop() }  // after the notice, which reads the same window
    // The canceller compares the mic with the call, so it needs both.
    let canceller = options.echoCancel && input == nil && sources == ["mic", "call"] ? try EchoCanceller() : nil
    let callCapture = CallCapture(apps: callApps, meter: options.meter)
    var callFrames: AsyncStream<AudioFrame>?
    if let input {
        let diarizer = diarize == true ? try await models.diarizer() : nil
        var frames = try fileFrames(input)
        if let diarizer { frames = diarizer.feeding(frames) }
        let listener = try await makeListener(speaker: options.speaker, source: .file, diarizer: diarizer)
        pipelines.append(Pipeline(listener: listener, frames: frames, stop: nil))
    } else {
        if sources.contains("mic") {
            if let reason = await MicCapture.requestPermission() {
                mute?.stop()
                fail("microphone access \(reason): allow Otto (or your terminal app) in System Settings > Privacy & Security > Microphone")
            }
            let listener = try await makeListener(speaker: options.speaker, source: .mic)
            let capture = MicCapture()
            // A call may be playing already, and the canceller has to hear it from the mic's first sample on, not only
            // once the models of the call pipeline are loaded.
            if let canceller { callFrames = canceller.hearing(callCapture.start()) }
            var frames = try capture.start(channel: options.channel, meter: options.meter)
            if let canceller {
                frames = canceller.cleaning(frames)
                report("[echo: cancellation on]")
            }
            if let mute { frames = mute.silencing(frames) }
            if let seconds = options.testStopMicAfter {
                Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    capture.simulateDeviceChange()
                }
            }
            pipelines.append(Pipeline(listener: listener, frames: frames, stop: { capture.stop() }))
        }
        if sources.contains("call") {
            var diarizer: CallDiarizer?
            if diarize != false {
                do {
                    // A transcript without speakers is better than none, for example on a slow network after an update.
                    // `meetcap-app.sh start` stops a capture that shows no progress for 2 minutes.
                    diarizer = try await waiting(atMost: .seconds(90)) { try await models.diarizer() }
                    if diarizer == nil {
                        report("[speakers: not told apart in this meeting; the model is still being downloaded]")
                    }
                } catch {
                    report("[speakers: not told apart in this meeting; the model is not available: \(error)]")
                }
            }
            var namer: SpeakerNamer?
            // Also without a diarizer: it notes who is on the call.
            if diarize != false, names, callApps.contains(slackBundleID) {
                let file = SpeakersFile(url: options.output.deletingLastPathComponent().appendingPathComponent("speakers.json"))
                namer = SpeakerNamer(file: file)
            }
            reader = namer.map { HuddleReader(namer: $0) }
            let listener = try await makeListener(speaker: callSpeaker, source: .call, diarizer: diarizer, namer: namer)
            var frames = callFrames ?? callCapture.start()
            reader?.start()
            if let diarizer { frames = diarizer.feeding(frames) }
            pipelines.append(Pipeline(listener: listener, frames: frames, stop: { callCapture.stop() }))
        }
    }
    setup.finish()
    report(String(format: "[models ready in %.1fs]", Date().timeIntervalSince(loadStart)))
    report("[listening → \(options.output.path); Ctrl-C to stop]")
    if let pidFile { try "\(getpid())\n".write(to: pidFile, atomically: true, encoding: .utf8) }
    defer { if let pidFile { try? FileManager.default.removeItem(at: pidFile) } }

    // The user's own stream is the first pipeline: the mic, or the --input file.
    var triggerRun: TriggerRun?
    let folder = options.output.deletingLastPathComponent()
    let asks = folder.appendingPathComponent("asks.txt")
    if let triggers, let own = pipelines.first?.listener {
        triggerRun = try TriggerRun(config: triggers, asks: asks, lines: lines, listener: own, mute: mute)
    }
    defer { triggerRun?.stop() }

    let tasks = pipelines.map { pipeline in
        Task {
            for await frame in pipeline.frames {
                try await pipeline.listener.consume(frame)
            }
        }
    }
    // Ends the streams; the open utterances are flushed below.
    let endStreams: @MainActor () -> Void = {
        for (pipeline, task) in zip(pipelines, tasks) {
            if let stop = pipeline.stop { stop() } else { task.cancel() }
        }
        notice?.stop()
    }
    var endedHere = false
    let endMeeting: @MainActor (String) -> Void = { reason in
        guard !endedHere else { return }
        endedHere = true
        report("[ending the meeting: \(reason)]")
        // Tells `otto watch` that this is not a crash, as `otto stop` does.
        FileManager.default.createFile(atPath: folder.appendingPathComponent(".stopping").path, contents: nil)
        endStreams()
    }
    notice?.start()
    reminders?.start { endMeeting("chosen in the reminder") }
    defer { reminders?.stop() }
    let callEnd = endWithCall ? Task {
        await callToEnd(apps: callApps)
        if !Task.isCancelled { endMeeting("the call ended") }
    } : nil
    defer { callEnd?.cancel() }
    interrupts.action = { _ in endStreams() }

    for (pipeline, task) in zip(pipelines, tasks) {
        do {
            try await task.value
        } catch is CancellationError {}
        try await pipeline.listener.flush()
    }
    try await sink.flush()
    lineFeed.finish()
    await triggerRun?.drain()
    // After the last line, so the summary is written from the whole transcript.
    if endedHere { try EventWriter(url: asks).write(TriggerEvent(.stop, at: Date())) }

    if let delay = await canceller?.delay { report("[echo: the call reached the mic after \(delay) ms]") }
    for pipeline in pipelines {
        let latencies = await pipeline.listener.latencies.sorted()
        guard !latencies.isEmpty else { continue }
        let pick = { (q: Double) in latencies[min(latencies.count - 1, Int(Double(latencies.count) * q))] }
        report(String(
            format: "[%@: %d lines; end-of-speech → line latency: median %.2fs, p90 %.2fs, max %.2fs]",
            await pipeline.listener.speaker, latencies.count, pick(0.5), pick(0.9), latencies.last!
        ))
    }
    await notice?.stopped(within: 7)
    interrupts.stop()
}

func loadConfig(_ args: [String]) throws -> Config {
    guard let path = option("--config", in: args) else { return try Config.load() }
    guard FileManager.default.fileExists(atPath: path) else { fail("no such file: \(path)") }
    return try Config.load(from: URL(fileURLWithPath: path))
}

@MainActor
func run(_ command: String, _ args: [String]) async throws {
    switch command {
    case "transcribe":
        guard let path = args.first, !path.hasPrefix("--") else { fail(usage) }
        try await transcribe(path: path, version: option("--model", in: args).map(parseModel) ?? .v3)
    case "processes":
        print("pid\tbundle ID\texecutable\tstate")
        try listAudioProcesses().forEach { print($0) }
    case "huddle":
        let text = option("--watch", in: args) ?? "0"
        guard let watch = Double(text), watch >= 0 else { fail("bad --watch '\(text)'") }
        try watchHuddle(seconds: watch)
    case "calls":
        let text = option("--watch", in: args) ?? "0"
        guard let watch = Double(text), watch >= 0 else { fail("bad --watch '\(text)'") }
        try await watchCalls(apps: loadConfig(args).callApps, seconds: watch)
    case "ax-dump":
        guard let path = args.first, !path.hasPrefix("--") else { fail(usage) }
        var watch = 0.0
        if let text = option("--watch", in: args) {
            guard let value = Double(text), value >= 0 else { fail("bad --watch '\(text)'") }
            watch = value
        }
        try dumpAccessibility(
            bundleID: option("--app", in: args) ?? slackBundleID, windowFilter: option("--window", in: args),
            dir: URL(fileURLWithPath: path), watch: watch)
    case "config":
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(loadConfig(args)), as: UTF8.self))
    case "download-models":
        try await downloadModels(quick: args.contains("--quick"), asLog: args.contains("--log"))
    case "listen":
        let config = try loadConfig(args)
        var options = ListenOptions()
        options.channel = config.micChannel
        options.speaker = config.userName
        if let out = option("--out", in: args) { options.output = URL(fileURLWithPath: out) }
        if let speaker = option("--speaker", in: args) { options.speaker = speaker }
        if let model = option("--model", in: args) { options.model = parseModel(model) }
        if let final = option("--final", in: args) {
            guard let value = FinalText(rawValue: final) else { fail("unknown --final '\(final)'\n\(usage)") }
            options.finalText = value
        }
        if let ms = option("--eou-debounce", in: args) {
            guard let value = Int(ms), value >= 0 else { fail("bad --eou-debounce '\(ms)'") }
            options.eouDebounceMs = value
        }
        // For testing the mic watchdog; not in the usage text.
        options.testStopMicAfter = option("--test-stop-mic", in: args).flatMap(Double.init)
        options.meter = args.contains("--meter")
        if args.contains("--echo-cancel") { fail("error: --echo-cancel is gone; echo cancellation is on unless --no-echo-cancel") }
        options.echoCancel = !args.contains("--no-echo-cancel")
        if let channel = option("--channel", in: args) {
            guard let value = Int(channel), value >= 1 else { fail("bad --channel '\(channel)'") }
            options.channel = value
        }
        let input = option("--input", in: args).map { URL(fileURLWithPath: $0) }
        if let input, !FileManager.default.fileExists(atPath: input.path) { fail("no such file: \(input.path)") }
        let pidFile = option("--pid-file", in: args).map { URL(fileURLWithPath: $0) }
        let sources = Set((option("--sources", in: args) ?? "mic,call").split(separator: ",").map(String.init))
        guard !sources.isEmpty, sources.isSubset(of: ["mic", "call"]) else { fail("bad --sources; use mic, call or mic,call") }
        let callApps = option("--call-apps", in: args).map { $0.split(separator: ",").map(String.init) } ?? config.callApps
        let triggers = input == nil ? sources.contains("mic") && !args.contains("--no-triggers") : args.contains("--triggers")
        let notice = input == nil && sources.contains("call") ? CallNotice(
            config: config, callApps: callApps, folder: options.output.deletingLastPathComponent(),
            evenAlone: args.contains("--test-notice-alone"),  // not in the usage text either
            settings: { [file = option("--config", in: args).map { URL(fileURLWithPath: $0) } ?? Config.url] in try? Config.load(from: file) }) : nil
        try await listen(
            options, sources: sources, callApps: callApps, callSpeaker: option("--call-speaker", in: args) ?? "Call",
            dropBleed: !args.contains("--keep-bleed"),
            diarize: args.contains("--no-diarize") ? false : args.contains("--diarize") ? true : nil,
            names: !args.contains("--no-names"), triggers: triggers ? config : nil,
            endWithCall: args.contains("--end-with-call"), notice: notice, input: input, pidFile: pidFile)
    default:
        fail(usage)
    }
}

var arguments = Array(CommandLine.arguments.dropFirst())
// Opened from Finder: start the menu bar app. In a terminal, no arguments means the usage text.
let menuApp = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/Otto Menu.app")
if arguments.isEmpty, isatty(STDOUT_FILENO) == 0, FileManager.default.fileExists(atPath: menuApp.path) {
    NSWorkspace.shared.openApplication(at: menuApp, configuration: NSWorkspace.OpenConfiguration()) { _, error in
        if let error { fail("error: cannot open the menu bar app: \(error.localizedDescription)") }
        exit(0)
    }
    RunLoop.main.run()
}
guard let command = arguments.first else { fail(usage) }
arguments.removeFirst()
AppLogger.minimumLevel = arguments.contains("--verbose") ? .info : .warning

Task {
    do {
        try await run(command, arguments)
        exit(0)
    } catch {
        fail("error: \(error)")
    }
}
// Global hotkeys arrive through the AppKit event loop, so it owns the main thread. `.prohibited` keeps the plain
// binary out of the Dock, like LSUIElement does for the bundle.
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
