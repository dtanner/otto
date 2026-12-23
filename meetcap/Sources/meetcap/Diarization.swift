import CoreML
import FluidAudio
import Foundation

/// Streaming Nemotron 3 diarization of the call stream: who spoke when, as 8 speaker slots at 10 ms frames.
///
/// It is fed every sample the call pipeline sees, in the same order, so a sample index means the same moment in
/// both. The call listener asks it which slot spoke during each word of a finished utterance. The model
/// finalizes a frame about 1 s after it is heard, which is shorter than the end-of-utterance wait, so the answer
/// is usually ready when asked.
actor CallDiarizer {
    static let frameSamples = 160  // 10 ms at 16 kHz
    /// A slot counts as speaking in a frame at or above this probability.
    static let activeThreshold: Float = 0.5

    private let diarizer: Nemotron3Diarizer
    private let numSpeakers: Int
    private let chunkFrames: Int
    private var failedChunks = 0
    /// Finalized per-frame probabilities, `numSpeakers` per frame, from frame 0 of the stream.
    private var predictions: [Float] = []
    private var samplesIn = 0
    private var waiters: [(frame: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private let feed: AsyncStream<[Float]>.Continuation
    private var feedTask: Task<Void, Never>?

    /// `Speaker N` numbers by order of first appearance in the transcript, which can differ from the slot order.
    private var numbers: [Int: Int] = [:]

    var framesFinalized: Int { predictions.count / numSpeakers }

    func speakerNumber(slot: Int) -> Int {
        if let number = numbers[slot] { return number }
        let number = numbers.count + 1
        numbers[slot] = number
        return number
    }

    init(config: Nemotron3Config = .fast, progressHandler: ProgressHandler? = nil) async throws {
        let models = try await Self.loadModels(config: config, progressHandler: progressHandler)
        diarizer = Nemotron3Diarizer(config: config, models: models)
        numSpeakers = config.numSpeakers
        chunkFrames = config.chunkLen * config.subsamplingFactor
        let (stream, continuation) = AsyncStream.makeStream(of: [Float].self, bufferingPolicy: .unbounded)
        feed = continuation
        feedTask = Task { [weak self] in
            for await samples in stream {
                await self?.process(samples)
            }
        }
    }

    /// A model that Core ML cannot load is taken for damaged and downloaded again, once. The old copy comes back when
    /// that fails, since it may have been fine.
    private static func loadModels(
        config: Nemotron3Config, progressHandler: ProgressHandler?
    ) async throws -> Nemotron3Models {
        do {
            return try await Nemotron3Models.loadFromHuggingFace(config: config, progressHandler: progressHandler)
        } catch let error as NSError where error.domain == MLModelErrorDomain {
            report("[speakers: the model does not load, so it is downloaded again: \(error.localizedDescription)]")
            let files = FileManager.default
            let folder = SetupProgress.modelsFolder.appendingPathComponent(Repo.nemotron3Diarization.folderName)
            let aside = folder.appendingPathExtension("old")
            try? files.removeItem(at: aside)
            try files.moveItem(at: folder, to: aside)
            do {
                let models = try await Nemotron3Models.loadFromHuggingFace(config: config, progressHandler: progressHandler)
                try? files.removeItem(at: aside)
                return models
            } catch {
                try? files.removeItem(at: folder)
                try? files.moveItem(at: aside, to: folder)
                throw error
            }
        }
    }

    /// Queues samples without waiting for inference, so the ASR pipeline is never held up by diarization.
    nonisolated func add(_ samples: [Float]) {
        feed.yield(samples)
    }

    /// Passes `frames` through unchanged and feeds each to the diarizer as it arrives. The listener may sit waiting
    /// for diarization of an utterance's last frames; feeding from here, not from the listener, keeps the diarizer
    /// getting the audio it needs to get there.
    nonisolated func feeding(_ frames: AsyncStream<AudioFrame>) -> AsyncStream<AudioFrame> {
        let (out, continuation) = AsyncStream.makeStream(of: AudioFrame.self, bufferingPolicy: .unbounded)
        let task = Task {
            for await frame in frames {
                add(frame.samples)
                continuation.yield(frame)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return out
    }

    private var gain = LevelGain()

    private func process(_ samples: [Float]) {
        samplesIn += samples.count
        do {
            diarizer.appendAudio(gain.apply(samples))
            for chunk in try diarizer.processBufferedAudio() { predictions += chunk.probabilities }
        } catch {
            report("diarization failed: \(error)")
            // The failed chunk is lost, and so are chunks that worked in the same call.
            failedChunks += 1
            fillWithSilence(to: diarizer.streamedFrameCount + failedChunks * chunkFrames)
        }
        resumeWaiters()
    }

    /// Stands in for frames that were lost, so later ones keep their time.
    private func fillWithSilence(to frame: Int) {
        predictions += [Float](repeating: 0, count: max(0, frame - framesFinalized) * numSpeakers)
    }

    /// Waits until frames up to `sample` are final, or `timeout` passes (then the frames that exist are used).
    func waitFor(sample: Int, timeout: Duration = .seconds(3)) async {
        let frame = sample / Self.frameSamples
        guard frame >= framesFinalized else { return }
        await withCheckedContinuation { continuation in
            waiters.append((frame, continuation))
            Task {
                try? await Task.sleep(for: timeout)
                self.timeOut(frame: frame)
            }
        }
    }

    private func timeOut(frame: Int) {
        guard let index = waiters.firstIndex(where: { $0.frame == frame }) else { return }
        report("  (diarization: timed out waiting for frame \(frame), have \(framesFinalized))")
        waiters.remove(at: index).continuation.resume()
    }

    private func resumeWaiters() {
        let ready = waiters.filter { $0.frame < framesFinalized }
        waiters.removeAll { $0.frame < framesFinalized }
        for waiter in ready { waiter.continuation.resume() }
    }

    /// Summed probability per slot over the frames of `samples`, counting only frames where the slot is active.
    func activity(samples range: Range<Int>) -> [Float] {
        var sums = [Float](repeating: 0, count: numSpeakers)
        let first = max(0, range.lowerBound / Self.frameSamples)
        let last = min(framesFinalized, (range.upperBound + Self.frameSamples - 1) / Self.frameSamples)
        guard first < last else { return sums }
        for frame in first..<last {
            for slot in 0..<numSpeakers {
                let p = predictions[frame * numSpeakers + slot]
                if p >= Self.activeThreshold { sums[slot] += p }
            }
        }
        return sums
    }

    /// Drains the remaining audio at shutdown.
    func finish() async {
        feed.finish()
        await feedTask?.value
        do {
            for chunk in try diarizer.finishStream() { predictions += chunk.probabilities }
        } catch {
            report("diarization finalize failed: \(error)")
            fillWithSilence(to: samplesIn / Self.frameSamples + 1)
        }
        resumeWaiters()
    }
}

/// Slow automatic gain toward a fixed speech level.
///
/// The process tap delivers call audio after the system volume, so its level follows the volume setting: at a
/// moderate volume it peaked at 0.09 where the same file peaks at 0.89. At that level a streaming diarizer put a new speaker's
/// first turn into another speaker's slot; normalized, it did not. ASR and VAD were unaffected, so only the
/// diarizer's input is scaled.
struct LevelGain {
    /// Target RMS of speech (about -20 dBFS).
    var target: Float = 0.1
    var maxGain: Float = 30
    /// Blocks quieter than this RMS (about -60 dBFS) are silence and leave the level estimate alone.
    var floor: Float = 0.001
    /// Time constants of the level estimate: fast when it rises, so a soft first word does not leave a huge gain
    /// on the speech after it, and slow when it falls, so pauses between words do not pump the gain.
    var attack: Float = 0.2
    var release: Float = 3
    private var level: Float = 0

    mutating func apply(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return samples }
        let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        if rms > floor {
            let seconds = rms > level ? attack : release
            let alpha = min(1, Float(samples.count) / (Float(sampleRate) * seconds))
            level += alpha * (rms - level)
        }
        guard level > 0 else { return samples }
        let g = min(maxGain, max(1, target / level))
        return samples.map { min(1, max(-1, $0 * g)) }
    }
}

extension WordTiming {
    /// About when the word is over. `endTime` stretches across any silence after it (to the next token), so it is
    /// limited to the time a word of this length takes.
    var heardEnd: TimeInterval { min(endTime, startTime + max(0.4, 0.08 * Double(word.count))) }
}

/// One stretch of an utterance attributed to one speaker slot (nil: no slot was active).
struct SpeakerRun {
    var slot: Int?
    var words: [WordTiming]
    var start: TimeInterval { words.first?.startTime ?? 0 }
    var end: TimeInterval { words.last?.endTime ?? 0 }
    var heardEnd: TimeInterval { words.last?.heardEnd ?? 0 }
    var text: String { words.map(\.word).joined(separator: " ") }
}

/// Splits an utterance's words into runs by speaker slot.
///
/// Each word goes to the slot most active during it. Runs too short to trust (under `minRunSeconds` and
/// `minRunWords`) are folded into a neighbor, as are words no slot claimed, so a brief diarization flicker does not
/// cut a sentence in two. The neighbor is the one closest in time (a trailing word belongs with the words right
/// before it, not with the next speaker after a pause), or the longer one when the gaps are about equal.
func speakerRuns(
    words: [WordTiming], slots: [Int?], minRunSeconds: TimeInterval = 1.0, minRunWords: Int = 3
) -> [SpeakerRun] {
    var runs: [SpeakerRun] = []
    for (word, slot) in zip(words, slots) {
        if let last = runs.last, last.slot == slot {
            runs[runs.count - 1].words.append(word)
        } else {
            runs.append(SpeakerRun(slot: slot, words: [word]))
        }
    }
    func isWeak(_ run: SpeakerRun) -> Bool {
        run.slot == nil || (run.end - run.start < minRunSeconds && run.words.count < minRunWords)
    }
    // Fold the weakest run into a neighbor until every run is solid or one run is left.
    while runs.count > 1, let index = runs.indices.filter({ isWeak(runs[$0]) })
        .min(by: { runs[$0].words.count < runs[$1].words.count })
    {
        let left = index > 0 ? index - 1 : nil
        let right = index < runs.count - 1 ? index + 1 : nil
        let target: Int
        switch (left, right) {
        case let (l?, r?):
            let leftGap = runs[index].start - runs[l].heardEnd
            let rightGap = runs[r].start - runs[index].heardEnd
            if abs(leftGap - rightGap) > 0.25 {
                target = leftGap < rightGap ? l : r
            } else {
                target = runs[l].words.count >= runs[r].words.count ? l : r
            }
        case let (l?, nil): target = l
        case let (nil, r?): target = r
        default: return runs
        }
        let run = runs.remove(at: index)
        let into = target < index ? target : target - 1
        if target < index {
            runs[into].words.append(contentsOf: run.words)
        } else {
            runs[into].words.insert(contentsOf: run.words, at: 0)
        }
        // Neighbors that now share a slot become one run.
        var merged: [SpeakerRun] = []
        for r in runs {
            if let last = merged.last, last.slot == r.slot {
                merged[merged.count - 1].words.append(contentsOf: r.words)
            } else {
                merged.append(r)
            }
        }
        runs = merged
    }
    return runs
}
