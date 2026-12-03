import AudioCommon
import AVFoundation
import CoreML
import Foundation
import KokoroTTS
import NaturalLanguage

/// Serializes Kokoro-82M download + warmup into a single shared in-flight task.
private actor KokoroModelStore {
    private var loadedModel: KokoroTTSModel?
    private var loadingTask: Task<KokoroTTSModel, Error>?
    private var progressSubscribers: [UUID: @Sendable (Double, String) -> Void] = [:]

    var isWarm: Bool {
        loadedModel != nil
    }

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

        let task = Task<KokoroTTSModel, Error> {
            // `kokoro_5s.mlmodelc` requires `.cpuOnly` (Apple Silicon AMX/BNNS);
            // `.all` and `.cpuAndGPU` fail Espresso/E5RT MIL compilation with error -14.
            let model = try await KokoroTTSModel.fromPretrained(
                modelId: KokoroTTSModel.defaultModelId,
                voice: KokoroTTSModel.defaultVoice,
                computeUnits: .cpuOnly,
                warmUp: true
            ) { fraction, status in
                Task {
                    await self.broadcastProgress(fraction, status)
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
    private let modelStore = KokoroModelStore()
    private let stateLock = NSLock()
    private var isWarmCachedFlag: Bool = false

    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var activeTask: Task<Void, Never>?
    private var activeGate: ChunkBackpressureGate?
    private var activeGenerationID: UUID = UUID()

    static var isModelCachedLocally: Bool {
        guard let dir = try? HuggingFaceDownloader.getCacheDirectory(for: KokoroTTSModel.defaultModelId) else {
            return false
        }
        let fm = FileManager.default
        let coreMLPath = dir.appendingPathComponent("kokoro_5s.mlmodelc").path
        let vocabPath = dir.appendingPathComponent("vocab_index.json").path
        return fm.fileExists(atPath: coreMLPath) && fm.fileExists(atPath: vocabPath)
    }

    var isWarmInRAM: Bool {
        stateLock.withLock { isWarmCachedFlag }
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
                // Silent background warmup failure will surface if user explicitly invokes speech
            }
        }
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
        voice: KokoroVoicePreset,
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
                    await onPreparing(needsDownload ? 0.0 : nil, needsDownload ? "Downloading Kokoro voice…" : "Loading Kokoro voice…")
                }

                let model = try await self.modelStore.ensureLoaded { fraction, _ in
                    Task { @MainActor in
                        onPreparing(fraction, "Downloading Kokoro voice…")
                    }
                }
                self.stateLock.withLock { self.isWarmCachedFlag = true }

                guard self.isCurrentGeneration(genID), !Task.isCancelled else { return }

                let sampleRate = Double(KokoroTTSModel.outputSampleRate)
                guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                    await onError("Unable to initialize 24 kHz audio output.")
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
                    : KokoroTTSModel.defaultVoice
                let speedVal = speed.floatValue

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
                        speed: speedVal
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
