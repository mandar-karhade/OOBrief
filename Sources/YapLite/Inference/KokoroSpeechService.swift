import AudioCommon
import AVFoundation
import CoreML
import Foundation
import NaturalLanguage
import SupertonicTTS

/// Serializes Supertonic-3 44.1 kHz download + CoreML compilation + warmup into one shared task.
private actor SupertonicModelStore {
    private var loadedModel: SupertonicTTSModel?
    private var loadingTask: Task<SupertonicTTSModel, Error>?
    private var progressSubscribers: [UUID: @Sendable (Double, String) -> Void] = [:]

    func ensureLoaded(
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> SupertonicTTSModel {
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

        let task = Task<SupertonicTTSModel, Error> {
            // Try hardware-accelerated compute units first, falling back cleanly to `.cpuOnly`
            // if any CoreML graph hits an ANE/GPU MIL plan error on the host macOS version.
            let candidates: [MLComputeUnits] = [.all, .cpuAndGPU, .cpuOnly]
            let useOffline = KokoroSpeechService.isModelCachedLocally
            var lastError: Error?

            for (attemptIdx, units) in candidates.enumerated() {
                do {
                    let model = try await SupertonicTTSModel.fromPretrained(
                        modelId: SupertonicTTSModel.defaultModelId,
                        offlineMode: useOffline,
                        computeUnits: units
                    ) { fraction, status in
                        if attemptIdx == 0 {
                            Task {
                                self.broadcastProgress(fraction, status)
                            }
                        }
                    }
                    // Run a short warmup pass to verify prediction succeeds on these compute units
                    // and pay CoreML's first-call setup upfront.
                    let warmVoice = model.availableVoices.contains("F2") ? "F2" : model.defaultVoice
                    _ = try model.synthesize(
                        text: "Ready.",
                        voice: warmVoice,
                        language: "en",
                        options: SupertonicOptions(totalStep: 8, speed: 1.05, seed: 42)
                    )
                    return model
                } catch {
                    lastError = error
                }
            }

            throw lastError ?? NSError(
                domain: "OOBriefTTS",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to initialize Supertonic-3 voice engine."]
            )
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

    init(limit: Int = 3) {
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
    static let outputSampleRate: Double = 44_100.0
    /// 12 flow-matching ODE steps = Supertonic's highest studio-quality setting.
    static let studioQualitySteps: Int = 12

    private let modelStore = SupertonicModelStore()
    private let stateLock = NSLock()
    private var isWarmCachedFlag: Bool = false

    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var activeTask: Task<Void, Never>?
    private var activeGate: ChunkBackpressureGate?
    private var activeGenerationID: UUID = UUID()

    static var isModelCachedLocally: Bool {
        guard let dir = try? HuggingFaceDownloader.getCacheDirectory(for: SupertonicTTSModel.defaultModelId) else {
            return false
        }
        let fm = FileManager.default
        let hasGraphs = fm.fileExists(atPath: dir.appendingPathComponent("Vocoder.mlpackage").path)
            || fm.fileExists(atPath: dir.appendingPathComponent("compiled/Vocoder.mlmodelc").path)
        let hasIndexer = fm.fileExists(atPath: dir.appendingPathComponent("unicode_indexer.json").path)
        let hasVoice = fm.fileExists(atPath: dir.appendingPathComponent("voice_styles/F2.json").path)
        return hasGraphs && hasIndexer && hasVoice
    }

    var isWarmInRAM: Bool {
        stateLock.withLock { isWarmCachedFlag }
    }

    /// Downloads, compiles `.mlpackage` -> `.mlmodelc`, and warms up Supertonic-3 silently on launch.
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

    /// Used by `--tts-selftest` to verify model download, CoreML compilation, voices, and RTFx.
    func runSelfTest() async throws -> String {
        let t0 = CFAbsoluteTimeGetCurrent()
        let model = try await modelStore.ensureLoaded()
        let loadMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        let voices = model.availableVoices.joined(separator: ", ")

        let t1 = CFAbsoluteTimeGetCurrent()
        let testVoice = model.availableVoices.contains("F2") ? "F2" : model.defaultVoice
        let pcm = try model.synthesize(
            text: "OO Brief reads any selected text locally in crisp forty-four kilohertz studio audio.",
            voice: testVoice,
            language: "en",
            options: SupertonicOptions(totalStep: Self.studioQualitySteps, speed: 1.05, seed: 7)
        )
        let synthMs = Int((CFAbsoluteTimeGetCurrent() - t1) * 1000)
        let audioSec = Double(pcm.count) / Self.outputSampleRate
        return String(
            format: "Supertonic-3 OK | voices=[%@] | load=%dms | synth=%.2fs audio in %dms (%.1fx realtime)",
            voices, loadMs, audioSec, synthMs, audioSec / max(Double(synthMs) / 1000.0, 0.001)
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
        let sentences = Self.splitIntoSpeakableSegments(cleaned)
        guard !sentences.isEmpty else {
            Task { @MainActor in onFinished() }
            return
        }

        let genID = UUID()
        let gate = ChunkBackpressureGate(limit: 3)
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
                    await onPreparing(needsDownload ? 0.0 : nil, needsDownload ? "Downloading studio voices…" : "Preparing studio voice…")
                }

                let model = try await self.modelStore.ensureLoaded { fraction, _ in
                    Task { @MainActor in
                        onPreparing(fraction, "Downloading studio voices…")
                    }
                }
                self.stateLock.withLock { self.isWarmCachedFlag = true }

                guard self.isCurrentGeneration(genID), !Task.isCancelled else { return }

                guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.outputSampleRate, channels: 1) else {
                    await onError("Unable to initialize 44.1 kHz audio output.")
                    return
                }

                let engine = AVAudioEngine()
                let player = AVAudioPlayerNode()
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
                try engine.start()
                player.play()

                let attached = self.attachEngineIfCurrent(genID: genID, engine: engine, player: player)
                if !attached || Task.isCancelled {
                    player.stop()
                    engine.stop()
                    return
                }

                let voiceID = model.availableVoices.contains(voice.rawValue)
                    ? voice.rawValue
                    : model.defaultVoice
                // Supertonic's natural baseline rate is ~1.05; scale smoothly with user speed choice.
                let effectiveSpeed = speed.floatValue * 1.03

                var scheduledCount = 0
                let completionGroup = DispatchGroup()

                for (idx, sentence) in sentences.enumerated() {
                    guard self.isCurrentGeneration(genID), !Task.isCancelled else { break }
                    guard await gate.acquire() else { break }
                    guard self.isCurrentGeneration(genID), !Task.isCancelled else {
                        await gate.release()
                        break
                    }

                    let samples = try model.synthesize(
                        text: sentence,
                        voice: voiceID,
                        language: "en",
                        options: SupertonicOptions(
                            totalStep: Self.studioQualitySteps,
                            speed: effectiveSpeed,
                            seed: 0
                        )
                    )

                    guard self.isCurrentGeneration(genID), !Task.isCancelled, !samples.isEmpty else {
                        await gate.release()
                        continue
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

                    let currentPreview = Self.compactPreview(sentence)
                    let nextPreview = (idx + 1 < sentences.count) ? Self.compactPreview(sentences[idx + 1]) : nil
                    if scheduledCount == 0 {
                        await onSpeakingChunk(currentPreview)
                    }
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

    private func attachEngineIfCurrent(genID: UUID, engine: AVAudioEngine, player: AVAudioPlayerNode) -> Bool {
        stateLock.withLock {
            guard activeGenerationID == genID else { return false }
            self.audioEngine = engine
            self.playerNode = player
            return true
        }
    }

    private func isCurrentGeneration(_ id: UUID) -> Bool {
        stateLock.withLock { activeGenerationID == id }
    }

    // MARK: - Markdown Stripping & Natural Sentence Segmentation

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
            (#"https?://\S+"#, "")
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

    static func splitIntoSpeakableSegments(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var segments: [String] = []
        let paragraphs = text.components(separatedBy: .newlines)

        for paragraph in paragraphs {
            let trimmedPara = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPara.isEmpty else { continue }

            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = trimmedPara
            tokenizer.enumerateTokens(in: trimmedPara.startIndex..<trimmedPara.endIndex) { range, _ in
                let sentence = String(trimmedPara[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if sentence.count <= 260 {
                    if !sentence.isEmpty {
                        segments.append(sentence)
                    }
                } else {
                    let clauses = sentence.components(separatedBy: CharacterSet(charactersIn: ";:"))
                    for clause in clauses {
                        let c = clause.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !c.isEmpty {
                            segments.append(c)
                        }
                    }
                }
                return true
            }
        }
        return segments
    }

    private static func compactPreview(_ sentence: String) -> String {
        let singleLine = sentence.replacingOccurrences(of: "\n", with: " ")
        if singleLine.count <= 52 {
            return singleLine
        }
        return String(singleLine.prefix(49)) + "…"
    }
}
