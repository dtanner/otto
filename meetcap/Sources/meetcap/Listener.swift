@preconcurrency import AVFoundation
import FluidAudio
import Foundation

/// Where the final text of an utterance comes from.
enum FinalText: String {
    /// Re-transcribe the utterance audio with Parakeet TDT (more accurate, ~tens of ms per utterance).
    case tdt
    /// Use the streaming EOU model's own transcript.
    case eou
}

struct ListenOptions {
    var speaker = "Me"
    var output = URL(fileURLWithPath: "transcript.txt")
    var finalText = FinalText.tdt
    var model = AsrModelVersion.v3
    var eouDebounceMs = 1280
    var vadThreshold: Float = 0.5
    /// End the utterance after this much VAD silence even if the EOU model never confirms.
    var fallbackSilence = 2.0
    /// Past this length an utterance ends at the next silent VAD chunk, and `maxUtteranceHard` later regardless.
    var maxUtterance = 30.0
    var maxUtteranceHard = 35.0
    /// End at a confirmed end-of-utterance only after this much continuous VAD silence. The EOU model can confirm
    /// during a quick turn change while the next speaker is already talking; cutting there splits a word in two.
    /// Usually the confirmation itself comes after a longer silence, so this adds no delay.
    var eouMinSilence = 0.5
    var preroll = 0.5
    /// Print audio level and VAD probability once a second.
    var meter = false
    /// 1-based input channel of the mic (multichannel audio interfaces).
    var channel = 1
    /// Remove the call playing on speakers from the mic.
    var echoCancel = true
    /// Stop the mic engine after this many seconds, to test its recovery.
    var testStopMicAfter: Double?
}

/// Why an utterance ended.
enum EndReason: String {
    case eou, silence, max, stop, cut
}

/// Segments a 16 kHz stream into utterances and writes one transcript line per utterance.
///
/// Silero VAD (256 ms chunks) opens an utterance. Audio is then fed to the streaming Parakeet EOU model until it
/// confirms end-of-utterance (or a VAD-silence / max-length fallback), and the utterance audio is transcribed.
actor Listener {
    private let options: ListenOptions
    private let vad: VadManager
    private let eou: StreamingEouAsrManager
    private let asr: AsrManager?
    private let sink: TranscriptSink
    private let source: LineSource
    /// Splits call utterances into `Speaker N` lines; nil labels every line with `options.speaker`.
    private let diarizer: CallDiarizer?
    /// Gets each `Speaker N` run's time span, to match it with the name the call app highlights.
    private let namer: SpeakerNamer?

    private var vadState: VadStreamState
    private var vadPending: [Float] = []
    private var preroll: [Float] = []

    private var utterance: [Float]?
    private var utteranceStart = Date()
    /// Samples of the stream handled so far, and the stream sample the open utterance starts at.
    private var consumed = 0
    private var utteranceStartSample = 0
    private var lastVoicedArrival = Date()
    private var silentSamples = 0
    /// Each ends the open utterance at the first chunk heard from `at` on, if it started before `startedBefore`.
    private var pendingCuts: [(startedBefore: Date, at: Date)] = []
    var isSpeaking: Bool { utterance != nil }

    private(set) var latencies: [Double] = []
    var speaker: String { options.speaker }

    private var meterSamples = 0
    private var meterSquares: Double = 0
    private var meterPeak: Float = 0
    private var meterMaxProb: Float = 0

    init(
        options: ListenOptions, source: LineSource, vad: VadManager, eou: StreamingEouAsrManager, asr: AsrManager?,
        sink: TranscriptSink, diarizer: CallDiarizer? = nil, namer: SpeakerNamer? = nil
    ) async throws {
        self.namer = namer
        self.diarizer = diarizer
        self.options = options
        self.vad = vad
        self.eou = eou
        self.asr = asr
        self.sink = sink
        self.source = source
        self.vadState = await vad.makeStreamState()
    }

    func consume(_ frame: AudioFrame) async throws {
        vadPending.append(contentsOf: frame.samples)
        while vadPending.count >= VadManager.chunkSize {
            let chunk = Array(vadPending.prefix(VadManager.chunkSize))
            vadPending.removeFirst(VadManager.chunkSize)
            // The frame arrived with its last sample, and some of it may be left for the next chunk.
            let start = frame.arrival.addingTimeInterval(-Double(vadPending.count + chunk.count) / Double(sampleRate))
            try await applyCuts(before: start)
            try await handle(chunk, arrival: frame.arrival)
        }
    }

    /// Ends the open utterance if it started before `time`, so what is said next gets its own line. Audio is handled a
    /// moment after it was heard; with `at`, what was heard before then still belongs to the utterance.
    func cut(startedBefore time: Date, at: Date = .distantPast) {
        pendingCuts.append((time, at))
    }

    /// Applies the cuts that are due before the chunk that starts at `start`.
    private func applyCuts(before start: Date) async throws {
        let due = pendingCuts.filter { $0.at <= start }
        pendingCuts.removeAll { $0.at <= start }
        if utterance != nil, due.contains(where: { utteranceStart < $0.startedBefore }) { try await endUtterance(.cut) }
    }

    /// Ends any open utterance (Ctrl-C / SIGTERM / end of file).
    func flush() async throws {
        // The stream has ended: diarize the rest so the open utterance's frames are final.
        await diarizer?.finish()
        if !vadPending.isEmpty, utterance != nil {
            utterance?.append(contentsOf: vadPending)
            try await feedEou(vadPending)
        }
        vadPending.removeAll()
        if utterance != nil { try await endUtterance(.stop) }
    }

    private func handle(_ chunk: [Float], arrival: Date) async throws {
        consumed += chunk.count
        let result = try await vad.processStreamingChunk(chunk, state: vadState, config: .default)
        vadState = result.state
        let voiced = result.probability >= options.vadThreshold
        if voiced, source == .call { await sink.callVoiced(at: arrival) }
        if options.meter { meter(chunk, probability: result.probability) }

        guard utterance != nil else {
            guard voiced else {
                preroll.append(contentsOf: chunk)
                let keep = Int(options.preroll * Double(sampleRate))
                if preroll.count > keep { preroll.removeFirst(preroll.count - keep) }
                return
            }
            let opening = preroll + chunk
            preroll.removeAll()
            utterance = opening
            utteranceStartSample = consumed - opening.count
            utteranceStart = arrival.addingTimeInterval(-Double(opening.count) / Double(sampleRate))
            lastVoicedArrival = arrival
            silentSamples = 0
            try await feedEou(opening)
            return
        }

        utterance?.append(contentsOf: chunk)
        try await feedEou(chunk)
        if voiced {
            lastVoicedArrival = arrival
            silentSamples = 0
        } else {
            silentSamples += chunk.count
        }

        if await eou.eouDetected, Double(silentSamples) >= options.eouMinSilence * Double(sampleRate) {
            try await endUtterance(.eou)
        } else if Double(silentSamples) >= options.fallbackSilence * Double(sampleRate) {
            try await endUtterance(.silence)
        } else if let length = utterance?.count,
            Double(length) >= (voiced ? options.maxUtteranceHard : options.maxUtterance) * Double(sampleRate)
        {
            try await endUtterance(.max)
        }
    }

    private func meter(_ chunk: [Float], probability: Float) {
        for x in chunk {
            meterSquares += Double(x * x)
            meterPeak = max(meterPeak, abs(x))
        }
        meterSamples += chunk.count
        meterMaxProb = max(meterMaxProb, probability)
        guard meterSamples >= sampleRate else { return }
        let rms = (meterSquares / Double(meterSamples)).squareRoot()
        report(String(
            format: "  [%@ meter rms %.1f dBFS, peak %.1f dBFS, max vad %.2f%@]",
            options.speaker, 20 * log10(max(rms, 1e-9)), 20 * log10(Double(max(meterPeak, 1e-9))), meterMaxProb,
            utterance == nil ? "" : ", in utterance"))
        meterSamples = 0
        meterSquares = 0
        meterPeak = 0
        meterMaxProb = 0
    }

    private func feedEou(_ samples: [Float]) async throws {
        let buffer = try makeBuffer(samples)
        _ = try await eou.process(audioBuffer: buffer)
    }

    private func endUtterance(_ reason: EndReason) async throws {
        guard var samples = utterance else { return }
        utterance = nil
        let utteranceSamples = samples.count
        let eouText = try await eou.finish()
        await eou.reset()

        let asrStart = Date()
        var text = eouText
        var words: [WordTiming] = []
        if options.finalText == .tdt, let asr {
            // TDT needs at least 1 s of audio.
            if samples.count < sampleRate { samples += [Float](repeating: 0, count: sampleRate - samples.count) }
            var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
            let result = try await asr.transcribe(samples, decoderState: &state)
            text = result.text
            words = buildWordTimings(from: result.tokenTimings ?? [])
        }
        let asrSeconds = Date().timeIntervalSince(asrStart)

        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            report(String(
                format: "  (%@: dropped empty %.1fs utterance, end=%@)", options.speaker, Double(samples.count) / 16_000,
                reason.rawValue))
            return
        }
        if let diarizer {
            try await writeBySpeaker(text: text, words: words, samples: utteranceSamples, diarizer: diarizer)
        } else {
            try await sink.line(source: source, start: utteranceStart, end: lastVoicedArrival, speaker: options.speaker, text: text)
        }
        let latency = Date().timeIntervalSince(lastVoicedArrival)
        if reason != .stop, reason != .cut { latencies.append(latency) }
        report(String(format: "  (%@ latency %.2fs, end=%@, asr %.0fms)", options.speaker, latency, reason.rawValue, asrSeconds * 1000))
    }
}

extension Listener {
    /// Writes the utterance as one line per speaker run, labeled `Speaker N` from the diarizer's slot.
    private func writeBySpeaker(text: String, words: [WordTiming], samples: Int, diarizer: CallDiarizer) async throws {
        let base = utteranceStartSample
        // TDT word times run about 0.2 s ahead of the audio (measured against samples/conversation.truth).
        let shift = 0.2
        // Only the frames up to the last word matter, not the trailing silence that confirmed the end.
        let lastWordEnd = words.last.map { base + Int(($0.endTime + shift) * Double(sampleRate)) }
        await diarizer.waitFor(sample: min(base + samples, lastWordEnd ?? base + samples))
        func slot(from: TimeInterval, to: TimeInterval) async -> Int? {
            let lower = base + Int(from * Double(sampleRate))
            let upper = max(base + Int(to * Double(sampleRate)), lower + 1)
            let sums = await diarizer.activity(samples: lower..<upper)
            guard let best = sums.indices.max(by: { sums[$0] < sums[$1] }), sums[best] > 0 else { return nil }
            return best
        }
        func label(_ slot: Int?) async -> String {
            guard let slot else { return options.speaker }
            return "Speaker \(await diarizer.speakerNumber(slot: slot))"
        }

        // Without word timings (EOU text), the whole utterance goes to its dominant speaker.
        guard !words.isEmpty else {
            let s = await slot(from: 0, to: Double(samples) / Double(sampleRate))
            return try await sink.line(
                source: source, start: utteranceStart, end: lastVoicedArrival, speaker: await label(s), text: text)
        }
        var slots: [Int?] = []
        // A word's end time stretches across any silence after it (to the next token), so judge each word on at most
        // its first 0.4 s; otherwise a speaker's last word reaches into the next speaker's turn.
        for word in words {
            let start = word.startTime + shift
            slots.append(await slot(from: start, to: start + min(word.endTime - word.startTime, 0.4)))
        }
        let runs = speakerRuns(words: words, slots: slots)
        var labels: [String] = []
        for run in runs { labels.append(await label(run.slot)) }
        if runs.count > 1 {
            report("  (\(options.speaker): split into \(runs.count) speaker runs: \(labels.joined(separator: ", ")))")
        }
        for (run, speaker) in zip(runs, labels) {
            try await sink.line(
                source: source, start: utteranceStart.addingTimeInterval(run.start),
                end: utteranceStart.addingTimeInterval(run.end), speaker: speaker, text: run.text)
            if run.slot != nil {
                await namer?.segment(
                    speaker: speaker, start: utteranceStart.addingTimeInterval(run.start + shift),
                    end: utteranceStart.addingTimeInterval(run.end + shift))
            }
        }
    }
}

private func makeBuffer(_ samples: [Float]) throws -> AVAudioPCMBuffer {
    let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false)!
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
        throw MeetcapError("cannot allocate audio buffer")
    }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { src in
        buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
    }
    return buffer
}

/// Appends `[HH:MM:SS] Speaker: text` lines; each write goes straight to the file. Shared by the mic and call
/// pipelines, so writes are serialized.
final class TranscriptWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let formatter: DateFormatter
    private let lock = NSLock()

    init(url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
    }

    func write(time: Date, speaker: String, text: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let line = "[\(formatter.string(from: time))] \(speaker): \(text)\n"
        try handle.write(contentsOf: Data(line.utf8))
        FileHandle.standardOutput.write(Data(line.utf8))
    }

    deinit { try? handle.close() }
}

func report(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
