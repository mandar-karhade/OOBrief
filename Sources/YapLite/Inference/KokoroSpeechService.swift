import AudioCommon
import AVFoundation
import CoreML
import Foundation
import KokoroTTS
import NaturalLanguage

/// Serializes Kokoro-82M download + warmup into one shared background task.
private actor KokoroModelStore {
    private var loadedModel: KokoroTTSModel?
    private var loadingTask: Task<KokoroTTSModel, Error>?
    private var progressSubscribers: [UUID: @Sendable (Double, String) -> Void] = [:]

    func ensureLoaded(
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> KokoroTTSModel {
        if let existing = loadedModel {
            return existing
        }

        let subID = UUID()
        if let onProgress {
            progressSubscribers[subID] = onProgress
        }
        defer {
            progressSubscribers.removeValue(forKey: subID)
        }

        if let inFlight = loadingTask {
            return try await inFlight.value
        }

        let useOffline = KokoroSpeechService.isModelCachedLocally
        let task = Task<KokoroTTSModel, Error> {
            // `kokoro_5s.mlmodelc` requires `.cpuOnly` (Apple Silicon AMX/BNNS).
            let model = try await KokoroTTSModel.fromPretrained(
                modelId: KokoroTTSModel.defaultModelId,
                voice: KokoroTTSModel.defaultVoice,
                offlineMode: useOffline,
                computeUnits: .cpuOnly,
                warmUp: true
            ) { fraction, status in
                Task {
                    self.broadcastProgress(fraction, status)
                }
            }
            return model
        }
        loadingTask = task

        do {
            let model = try await task.value
            loadedModel = model
            loadingTask = nil
            return model
        } catch {
            loadingTask = nil
            throw error
        }
    }

    private func broadcastProgress(_ fraction: Double, _ status: String) {
        for handler in progressSubscribers.values {
            handler(fraction, status)
        }
    }
}

/// Bounded counter that limits how many synthesized audio chunks are buffered ahead of playback.
private actor ChunkBackpressureGate {
    private let limit: Int
    private var inFlight: Int = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isClosed: Bool = false

    init(limit: Int = 4) {
        self.limit = limit
    }

    func acquire() async -> Bool {
        if isClosed { return false }
        if inFlight < limit {
            inFlight += 1
            return true
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
        if isClosed { return false }
        inFlight += 1
        return true
    }

    func release() {
        inFlight = max(0, inFlight - 1)
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        }
    }

    func close() {
        isClosed = true
        let pending = waiters
        waiters.removeAll()
        for cont in pending {
            cont.resume()
        }
    }
}

final class KokoroSpeechService: @unchecked Sendable {
    static let outputSampleRate: Double = Double(KokoroTTSModel.outputSampleRate)
    /// 160 ms natural breath pause between sentence groups at 24 kHz.
    private static let interGroupSilenceSamples: Int = Int(0.16 * Double(KokoroTTSModel.outputSampleRate))

    private let modelStore = KokoroModelStore()
    private let stateLock = NSLock()
    private var isWarmCachedFlag: Bool = false

    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var timePitchNode: AVAudioUnitTimePitch?
    private var activeTask: Task<Void, Never>?
    private var activeGate: ChunkBackpressureGate?
    private var activeGenerationID: UUID = UUID()

    static var isModelCachedLocally: Bool {
        guard let dir = try? HuggingFaceDownloader.getCacheDirectory(for: KokoroTTSModel.defaultModelId) else {
            return false
        }
        let fm = FileManager.default
        let hasModel = fm.fileExists(atPath: dir.appendingPathComponent("kokoro_5s.mlmodelc").path)
        let hasVocab = fm.fileExists(atPath: dir.appendingPathComponent("vocab_index.json").path)
        let hasHeart = fm.fileExists(atPath: dir.appendingPathComponent("voices/af_heart.json").path)
        return hasModel && hasVocab && hasHeart
    }

    var isWarmInRAM: Bool {
        stateLock.withLock { isWarmCachedFlag }
    }

    func updatePlaybackRate(_ speed: TTSSpeedChoice) {
        stateLock.withLock {
            timePitchNode?.rate = speed.floatValue
        }
    }

    /// Downloads (if needed) and warms up Kokoro-82M silently on app launch so speech is instant.
    func preloadSilently(onReady: (@MainActor () -> Void)? = nil) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.modelStore.ensureLoaded()
                self.stateLock.withLock { self.isWarmCachedFlag = true }
                if let onReady {
                    await onReady()
                }
            } catch {
                // Surfaced if user explicitly invokes speech
            }
        }
    }

    /// Used by `--tts-selftest` to verify offline load, Grade-A voices, and synthesis throughput.
    func runSelfTest() async throws -> String {
        let t0 = CFAbsoluteTimeGetCurrent()
        let model = try await modelStore.ensureLoaded()
        let loadMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)

        let t1 = CFAbsoluteTimeGetCurrent()
        let pcm = try model.synthesize(
            text: "Every Call. Every Speaker. Zero Cloud. Record system audio and your microphone natively on your Mac.",
            voice: TTSVoicePreset.afHeart.rawValue,
            language: "en",
            speed: 1.0
        )
        let synthMs = Int((CFAbsoluteTimeGetCurrent() - t1) * 1000)
        let audioSec = Double(pcm.count) / Self.outputSampleRate
        let hasBella = model.availableVoices.contains("af_bella")
        return String(
            format: "Kokoro-82M OK | af_heart=true af_bella=%@ | load=%dms | synth=%.2fs audio in %dms (%.1fx realtime)",
            hasBella ? "true" : "false", loadMs, audioSec, synthMs, audioSec / max(Double(synthMs) / 1000.0, 0.001)
        )
    }

    func stop() {
        let (taskToCancel, gateToClose, node, engine) = stateLock.withLock { () -> (Task<Void, Never>?, ChunkBackpressureGate?, AVAudioPlayerNode?, AVAudioEngine?) in
            activeGenerationID = UUID()
            let t = activeTask
            let g = activeGate
            let n = playerNode
            let e = audioEngine
            activeTask = nil
            activeGate = nil
            playerNode = nil
            timePitchNode = nil
            audioEngine = nil
            return (t, g, n, e)
        }

        taskToCancel?.cancel()
        if let gateToClose {
            Task { await gateToClose.close() }
        }
        node?.stop()
        engine?.stop()
    }

    func speak(
        rawText: String,
        voice: TTSVoicePreset,
        speed: TTSSpeedChoice,
        onPreparing: @escaping @MainActor (Double?, String) -> Void,
        onSpeakingChunk: @escaping @MainActor (String) -> Void,
        onFinished: @escaping @MainActor () -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) {
        stop()

        let cleaned = Self.cleanTextForSpeech(rawText)
        let groups = Self.packSentenceGroups(cleaned)
        guard !groups.isEmpty else {
            Task { @MainActor in onFinished() }
            return
        }

        let genID = UUID()
        let gate = ChunkBackpressureGate(limit: 4)
        let alreadyWarm = isWarmInRAM

        stateLock.withLock {
            activeGenerationID = genID
            activeGate = gate
        }

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                if !alreadyWarm {
                    let needsDownload = !Self.isModelCachedLocally
                    await onPreparing(needsDownload ? 0.0 : nil, needsDownload ? "Downloading Kokoro voice…" : "Loading Kokoro voice…")
                }

                let model = try await self.modelStore.ensureLoaded { fraction, _ in
                    Task { @MainActor in
                        onPreparing(fraction, "Downloading Kokoro voice…")
                    }
                }
                self.stateLock.withLock { self.isWarmCachedFlag = true }

                guard self.isCurrentGeneration(genID), !Task.isCancelled else { return }

                guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.outputSampleRate, channels: 1) else {
                    await onError("Unable to initialize 24 kHz audio output.")
                    return
                }

                let engine = AVAudioEngine()
                let player = AVAudioPlayerNode()
                let timePitch = AVAudioUnitTimePitch()
                timePitch.rate = speed.floatValue
                timePitch.pitch = 0

                engine.attach(player)
                engine.attach(timePitch)
                engine.connect(player, to: timePitch, format: format)
                engine.connect(timePitch, to: engine.mainMixerNode, format: format)
                try engine.start()

                let attached = self.attachEngineIfCurrent(
                    genID: genID,
                    engine: engine,
                    player: player,
                    timePitch: timePitch
                )
                if !attached || Task.isCancelled {
                    engine.stop()
                    return
                }

                let voiceID = model.availableVoices.contains(voice.rawValue)
                    ? voice.rawValue
                    : KokoroTTSModel.defaultVoice

                let prebufferTarget = min(2, groups.count)
                var scheduledCount = 0
                var playbackStarted = false
                let completionGroup = DispatchGroup()

                for (idx, groupText) in groups.enumerated() {
                    guard self.isCurrentGeneration(genID), !Task.isCancelled else { break }
                    guard await gate.acquire() else { break }
                    guard self.isCurrentGeneration(genID), !Task.isCancelled else {
                        await gate.release()
                        break
                    }

                    // Always synthesize at native speed 1.0 so Kokoro's 5s window & phoneme durations
                    // never clip; `AVAudioUnitTimePitch` applies user speed smoothly in CoreAudio.
                    var samples = try model.synthesize(
                        text: groupText,
                        voice: voiceID,
                        language: "en",
                        speed: 1.0
                    )

                    guard self.isCurrentGeneration(genID), !Task.isCancelled, !samples.isEmpty else {
                        await gate.release()
                        continue
                    }

                    // Append a natural 160 ms breath pause between sentence groups so transitions never jump.
                    if idx < groups.count - 1 {
                        samples.append(contentsOf: repeatElement(Float(0), count: Self.interGroupSilenceSamples))
                    }

                    guard let pcmBuffer = AVAudioPCMBuffer(
                        pcmFormat: format,
                        frameCapacity: AVAudioFrameCount(samples.count)
                    ) else {
                        await gate.release()
                        continue
                    }
                    pcmBuffer.frameLength = AVAudioFrameCount(samples.count)
                    if let channel = pcmBuffer.floatChannelData?[0] {
                        samples.withUnsafeBufferPointer { src in
                            if let base = src.baseAddress {
                                channel.update(from: base, count: samples.count)
                            }
                        }
                    }

                    let currentPreview = Self.compactPreview(groupText)
                    let nextPreview = (idx + 1 < groups.count) ? Self.compactPreview(groups[idx + 1]) : nil
                    scheduledCount += 1

                    completionGroup.enter()
                    player.scheduleBuffer(pcmBuffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                        completionGroup.leave()
                        Task { await gate.release() }
                        if let self, let nextPreview, self.isCurrentGeneration(genID) {
                            Task { @MainActor in
                                onSpeakingChunk(nextPreview)
                            }
                        }
                    }

                    // Pre-buffer before starting playback so short opening phrases never underrun.
                    if !playbackStarted && scheduledCount >= prebufferTarget {
                        playbackStarted = true
                        player.play()
                        await onSpeakingChunk(Self.compactPreview(groups[0]))
                    }
                }

                if !playbackStarted && scheduledCount > 0 && self.isCurrentGeneration(genID) && !Task.isCancelled {
                    playbackStarted = true
                    player.play()
                    await onSpeakingChunk(Self.compactPreview(groups[0]))
                }

                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    completionGroup.notify(queue: .global(qos: .userInitiated)) {
                        cont.resume()
                    }
                }

                if self.isCurrentGeneration(genID) {
                    self.stop()
                    await onFinished()
                }
            } catch {
                if self.isCurrentGeneration(genID) && !Task.isCancelled {
                    self.stop()
                    await onError(error.localizedDescription)
                }
            }
        }

        stateLock.withLock {
            if activeGenerationID == genID {
                activeTask = task
            } else {
                task.cancel()
            }
        }
    }

    private func attachEngineIfCurrent(
        genID: UUID,
        engine: AVAudioEngine,
        player: AVAudioPlayerNode,
        timePitch: AVAudioUnitTimePitch
    ) -> Bool {
        stateLock.withLock {
            guard activeGenerationID == genID else { return false }
            self.audioEngine = engine
            self.playerNode = player
            self.timePitchNode = timePitch
            return true
        }
    }

    private func isCurrentGeneration(_ id: UUID) -> Bool {
        stateLock.withLock { activeGenerationID == id }
    }

    // MARK: - Markdown Stripping & Goldilocks Phrase Grouping

    static func cleanTextForSpeech(_ raw: String) -> String {
        var text = raw
        if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]+\)"#) {
            text = linkRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: "$1"
            )
        }
        let patterns: [(String, String)] = [
            (#"```[a-zA-Z0-9_-]*"#, " "),
            (#"`+"#, ""),
            (#"(?m)^#{1,6}\s*"#, ""),
            (#"(?m)^\s*[-*+]\s*\[[ xX]\]\s*"#, ""),
            (#"(?m)^\s*[-*+]\s+"#, ""),
            (#"\*\*([^*]+)\*\*"#, "$1"),
            (#"__([^_]+)__"#, "$1"),
            (#"https?://\S+"#, ""),
            (#"\s*·\s*"#, ". "),
            (#"\s*→\s*"#, " to ")
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                text = regex.stringByReplacingMatches(
                    in: text,
                    range: NSRange(text.startIndex..., in: text),
                    withTemplate: replacement
                )
            }
        }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Groups short sentences together into ~120–240 char blocks (Kokoro's "Goldilocks" token range)
    /// so short headings like "Every Call. Every Speaker. Zero Cloud." flow smoothly in one pass.
    static func packSentenceGroups(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var rawSentences: [String] = []
        let paragraphs = text.components(separatedBy: .newlines)

        for paragraph in paragraphs {
            let trimmedPara = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPara.isEmpty else { continue }

            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = trimmedPara
            tokenizer.enumerateTokens(in: trimmedPara.startIndex..<trimmedPara.endIndex) { range, _ in
                let s = String(trimmedPara[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty {
                    rawSentences.append(s)
                }
                return true
            }
        }

        var groups: [String] = []
        var current = ""
        let targetGroupChars = 190

        for sentence in rawSentences {
            if current.isEmpty {
                current = sentence
            } else if current.count + 1 + sentence.count <= targetGroupChars {
                let needsDot = !".!?:;".contains(current.last ?? ".")
                current += (needsDot ? ". " : " ") + sentence
            } else {
                groups.append(current)
                current = sentence
            }
        }
        if !current.isEmpty {
            groups.append(current)
        }
        return groups
    }

    private static func compactPreview(_ sentence: String) -> String {
        let singleLine = sentence.replacingOccurrences(of: "\n", with: " ")
        if singleLine.count <= 52 {
            return singleLine
        }
        return String(singleLine.prefix(49)) + "…"
    }
}
