import AudioCommon
import AVFoundation
import Foundation
import KokoroTTS
import NaturalLanguage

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
    private let modelLock = NSLock()
    private var cachedModel: KokoroTTSModel?

    private let playbackLock = NSLock()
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

    private func ensureLoaded(
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> KokoroTTSModel {
        modelLock.lock()
        if let existing = cachedModel {
            modelLock.unlock()
            return existing
        }
        modelLock.unlock()

        let loaded = try await KokoroTTSModel.fromPretrained(
            modelId: KokoroTTSModel.defaultModelId,
            voice: KokoroTTSModel.defaultVoice,
            computeUnits: .all,
            warmUp: true
        ) { fraction, status in
            onProgress(fraction, status)
        }

        modelLock.lock()
        cachedModel = loaded
        modelLock.unlock()
        return loaded
    }

    func stop() {
        playbackLock.lock()
        activeGenerationID = UUID()
        let taskToCancel = activeTask
        let gateToClose = activeGate
        let node = playerNode
        let engine = audioEngine
        activeTask = nil
        activeGate = nil
        playerNode = nil
        audioEngine = nil
        playbackLock.unlock()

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

        playbackLock.lock()
        activeGenerationID = genID
        activeGate = gate
        playbackLock.unlock()

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let needsDownload = !Self.isModelCachedLocally
                if needsDownload {
                    await onPreparing(0.0, "Downloading Kokoro 82M voice…")
                } else {
                    await onPreparing(nil, "Preparing voice…")
                }

                let model = try await self.ensureLoaded { fraction, _ in
                    guard needsDownload else { return }
                    Task { @MainActor in
                        onPreparing(fraction, "Downloading Kokoro 82M voice…")
                    }
                }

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

                self.playbackLock.lock()
                if self.activeGenerationID != genID || Task.isCancelled {
                    self.playbackLock.unlock()
                    player.stop()
                    engine.stop()
                    return
                }
                self.audioEngine = engine
                self.playerNode = player
                self.playbackLock.unlock()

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

                // Wait asynchronously until all scheduled sentence buffers finish playing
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

        playbackLock.lock()
        activeTask = task
        playbackLock.unlock()
    }

    private func isCurrentGeneration(_ id: UUID) -> Bool {
        playbackLock.lock()
        defer { playbackLock.unlock() }
        return activeGenerationID == id
    }

    // MARK: - Markdown Stripping & Natural Sentence Segmentation

    static func cleanTextForSpeech(_ raw: String) -> String {
        var text = raw
        // Convert Markdown links [title](url) -> title
        if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]+\)"#) {
            text = linkRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: "$1"
            )
        }
        // Strip fenced code block markers, inline backticks, heading hashes, bold/italic stars, and task checkboxes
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
                    // Sub-split very long sentences on clause boundaries for <150ms first-audio latency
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
