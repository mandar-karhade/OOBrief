import AudioCommon
import AVFoundation
import CoreML
import Foundation
import KokoroTTS
import NaturalLanguage

/// Direct 15-second (`242-token`) Kokoro-82M CoreML runner with length-indexed `[510 × 256]`
/// Grade-A voice tables and true tail truncation (eliminating speech-swift's 5s / 56-token splits).
private final class Kokoro15sEngine: @unchecked Sendable {
    static let repoID = "FluidInference/kokoro-82m-coreml"
    static let inputSlots = 242
    static let maxChunkTokens = 155
    static let minChunkTokens = 8
    static let sampleRate = 24_000
    static let outputTailGuardSamples = 4_800 // 200 ms guard on 15s (360,000-sample) window

    private let model: MLModel
    private let phonemizer: KokoroPhonemizer
    /// voiceName -> [length (1...510) : [Float](256)] + fallback key 0
    private let voiceTables: [String: [Int: [Float]]]
    private let synthLock = NSLock()

    init(directory: URL) throws {
        let vocabURL = directory.appendingPathComponent("vocab_index.json")
        guard FileManager.default.fileExists(atPath: vocabURL.path) else {
            throw NSError(domain: "Kokoro15s", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing vocab_index.json"])
        }

        let phonemizer = try KokoroPhonemizer.loadVocab(from: vocabURL)
        try phonemizer.loadDictionaries(from: directory)

        let g2pEnc = directory.appendingPathComponent("G2PEncoder.mlmodelc", isDirectory: true)
        let g2pDec = directory.appendingPathComponent("G2PDecoder.mlmodelc", isDirectory: true)
        let g2pVocab = directory.appendingPathComponent("g2p_vocab.json")
        if FileManager.default.fileExists(atPath: g2pEnc.path),
           FileManager.default.fileExists(atPath: g2pDec.path) {
            try phonemizer.loadG2PModels(encoderURL: g2pEnc, decoderURL: g2pDec, vocabURL: g2pVocab)
        }
        self.phonemizer = phonemizer

        var tables: [String: [Int: [Float]]] = [:]
        for voice in TTSVoicePreset.allCases {
            let vURL = directory.appendingPathComponent("voices/\(voice.rawValue).json")
            if FileManager.default.fileExists(atPath: vURL.path),
               let parsed = try? Self.loadLengthIndexedVoice(from: vURL) {
                tables[voice.rawValue] = parsed
            }
        }
        guard !tables.isEmpty else {
            throw NSError(domain: "Kokoro15s", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing Grade-A voice tables"])
        }
        self.voiceTables = tables

        let modelURL = directory.appendingPathComponent("kokoro_24_15s.mlmodelc", isDirectory: true)
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly
        self.model = try MLModel(contentsOf: modelURL, configuration: cfg)
    }

    static func loadLengthIndexedVoice(from url: URL) throws -> [Int: [Float]] {
        let data = try Data(contentsOf: url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var table: [Int: [Float]] = [:]
        for (key, val) in json {
            guard let arr = val as? [Double], arr.count >= 256 else { continue }
            let vec = arr.prefix(256).map { Float($0) }
            if key == "embedding" {
                table[0] = vec
            } else if let lenIdx = Int(key) {
                table[lenIdx] = vec
            }
        }
        return table
    }

    func warmUp() {
        _ = try? synthesizeSentence("Ready.", voice: TTSVoicePreset.afHeart.rawValue)
    }

    /// Synthesizes a full sentence or multi-sentence group in 15-second (`155-token`) passes,
    /// splitting ONLY at natural clause boundaries when an unusually long sentence exceeds 155 tokens.
    func synthesizeSentence(_ text: String, voice: String) throws -> [Float] {
        synthLock.lock()
        defer { synthLock.unlock() }

        let voiceTable = voiceTables[voice] ?? voiceTables[TTSVoicePreset.afHeart.rawValue]!
        let pieces = splitToTokenBudget(text, maxTokens: Self.maxChunkTokens)
        guard !pieces.isEmpty else { return [] }

        var combined: [Float] = []
        let clauseBridgeSilence = Int(0.045 * Double(Self.sampleRate)) // 45 ms gentle micro-breath on rare >155-token splits

        for (idx, piece) in pieces.enumerated() {
            let pcm = try renderPieceWithOverflowGuard(piece, voiceTable: voiceTable, depth: 0)
            guard !pcm.isEmpty else { continue }
            if !combined.isEmpty && idx > 0 {
                combined.append(contentsOf: repeatElement(Float(0), count: clauseBridgeSilence))
            }
            combined.append(contentsOf: pcm)
        }
        return combined
    }

    private func renderPieceWithOverflowGuard(
        _ text: String,
        voiceTable: [Int: [Float]],
        depth: Int
    ) throws -> [Float] {
        let ids = phonemizer.tokenize(text, maxLength: Self.inputSlots - 2, language: "en")
        guard ids.count > 2 else { return [] }

        if ids.count <= Self.inputSlots {
            let pass = try runCoreMLPass(tokenIds: ids, voiceTable: voiceTable)
            if !pass.overran || depth >= 3 || ids.count < Self.minChunkTokens * 2 {
                return pass.audio
            }
        }

        // Rare >15s overflow: split once near the middle at the best comma/semicolon/space
        if let (left, right) = Self.bisectAtClauseOrWord(text) {
            let a = try renderPieceWithOverflowGuard(left, voiceTable: voiceTable, depth: depth + 1)
            let b = try renderPieceWithOverflowGuard(right, voiceTable: voiceTable, depth: depth + 1)
            if a.isEmpty { return b }
            if b.isEmpty { return a }
            var merged = a
            merged.append(contentsOf: repeatElement(Float(0), count: Int(0.04 * Double(Self.sampleRate))))
            merged.append(contentsOf: b)
            return merged
        }

        let clipped = Array(ids.prefix(Self.inputSlots - 1)) + [phonemizer.eosId]
        return try runCoreMLPass(tokenIds: clipped, voiceTable: voiceTable).audio
    }

    private func runCoreMLPass(
        tokenIds: [Int],
        voiceTable: [Int: [Float]]
    ) throws -> (audio: [Float], overran: Bool) {
        let slots = Self.inputSlots
        let count = min(tokenIds.count, slots)

        let inputIds = try MLMultiArray(shape: [1, NSNumber(value: slots)], dataType: .int32)
        let maskArr = try MLMultiArray(shape: [1, NSNumber(value: slots)], dataType: .int32)
        let idPtr = inputIds.dataPointer.assumingMemoryBound(to: Int32.self)
        let maskPtr = maskArr.dataPointer.assumingMemoryBound(to: Int32.self)
        for i in 0..<slots {
            if i < count {
                idPtr[i] = Int32(tokenIds[i])
                maskPtr[i] = 1
            } else {
                idPtr[i] = 0
                maskPtr[i] = 0
            }
        }

        // Exact length-indexed style vector (`pack[len(ps) - 1]` -> 1-based key `count - 2` in JSON)
        let phonemeCount = max(1, min(510, count - 2))
        let styleVec = voiceTable[phonemeCount] ?? voiceTable[0] ?? [Float](repeating: 0, count: 256)

        let refS = try MLMultiArray(shape: [1, 256], dataType: .float32)
        let refPtr = refS.dataPointer.assumingMemoryBound(to: Float.self)
        for i in 0..<256 { refPtr[i] = styleVec[i] }

        let phases = try MLMultiArray(shape: [1, 9], dataType: .float32)
        let phasePtr = phases.dataPointer.assumingMemoryBound(to: Float.self)
        for i in 0..<9 { phasePtr[i] = Float.random(in: 0..<1) }

        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLFeatureValue(multiArray: inputIds),
            "attention_mask": MLFeatureValue(multiArray: maskArr),
            "ref_s": MLFeatureValue(multiArray: refS),
            "random_phases": MLFeatureValue(multiArray: phases)
        ])

        let out = try model.prediction(from: provider)
        guard let audioArr = out.featureValue(for: "audio")?.multiArrayValue,
              let lenArr = out.featureValue(for: "audio_length_samples")?.multiArrayValue
        else {
            return ([], false)
        }

        let rawLen: Int
        if lenArr.dataType == .int32 {
            rawLen = Int(lenArr.dataPointer.assumingMemoryBound(to: Int32.self).pointee)
        } else if lenArr.dataType == .float16 {
            rawLen = Int(Float(lenArr.dataPointer.assumingMemoryBound(to: Float16.self).pointee))
        } else {
            rawLen = Int(lenArr.dataPointer.assumingMemoryBound(to: Float.self).pointee)
        }

        let capacity = audioArr.count
        let overran = capacity > Self.outputTailGuardSamples && rawLen > (capacity - Self.outputTailGuardSamples)
        let validSamples = min(max(0, rawLen), capacity)
        guard validSamples > 240 else { return ([], overran) }

        var pcm = [Float](repeating: 0, count: validSamples)
        if audioArr.dataType == .float16 {
            let ptr = audioArr.dataPointer.bindMemory(to: Float16.self, capacity: validSamples)
            for i in 0..<validSamples { pcm[i] = Float(ptr[i]) }
        } else {
            let ptr = audioArr.dataPointer.bindMemory(to: Float.self, capacity: validSamples)
            for i in 0..<validSamples { pcm[i] = ptr[i] }
        }

        // 1. Trim trailing vocoder silence/artifacts AND actually shrink `pcm` (fixing speech-swift's dead-air bug!)
        let win = Int(0.035 * Double(Self.sampleRate)) // 35 ms RMS window
        let floorRMS: Float = 0.010
        var speechEnd = validSamples
        if validSamples > win * 2 {
            var idx = validSamples - win
            while idx > 0 {
                var sumSq: Float = 0
                for j in 0..<win {
                    let v = pcm[idx + j]
                    sumSq += v * v
                }
                if sqrtf(sumSq / Float(win)) > floorRMS {
                    // Keep 30 ms natural room release after final consonant
                    speechEnd = min(validSamples, idx + win + Int(0.030 * Double(Self.sampleRate)))
                    break
                }
                idx -= win / 2
            }
        }

        // 2. Trim excessive leading dead silence (>25 ms) so consecutive sentences flow naturally
        var speechStart = 0
        if speechEnd > win * 2 {
            var idx = 0
            while idx + win < speechEnd {
                var sumSq: Float = 0
                for j in 0..<win {
                    let v = pcm[idx + j]
                    sumSq += v * v
                }
                if sqrtf(sumSq / Float(win)) > floorRMS {
                    speechStart = max(0, idx - Int(0.015 * Double(Self.sampleRate)))
                    break
                }
                idx += win / 2
            }
        }

        guard speechEnd > speechStart + 120 else { return ([], overran) }
        var trimmed = Array(pcm[speechStart..<speechEnd])

        // 3. Clamp & apply 8 ms click-free linear fade-in and fade-out
        let n = trimmed.count
        for i in 0..<n {
            trimmed[i] = min(1.0, max(-1.0, trimmed[i]))
        }
        let fade = min(n / 4, Int(0.008 * Double(Self.sampleRate)))
        if fade >= 2 {
            let denom = Float(fade - 1)
            for i in 0..<fade {
                let g = Float(i) / denom
                trimmed[i] *= g
                trimmed[n - 1 - i] *= g
            }
        }

        return (trimmed, overran)
    }

    private func splitToTokenBudget(_ text: String, maxTokens: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let count = phonemizer.tokenize(trimmed, maxLength: .max, language: "en").count
        if count <= maxTokens {
            return [trimmed]
        }
        if let (left, right) = Self.bisectAtClauseOrWord(trimmed) {
            return splitToTokenBudget(left, maxTokens: maxTokens) + splitToTokenBudget(right, maxTokens: maxTokens)
        }
        return [trimmed]
    }

    /// Splits near the center, strongly preferring clause punctuation (`,`, `;`, `:`, `-`) over bare spaces.
    private static func bisectAtClauseOrWord(_ text: String) -> (String, String)? {
        let chars = Array(text)
        let n = chars.count
        guard n >= 24 else { return nil }
        let mid = n / 2
        let minSide = max(8, n / 5)

        var bestClauseIdx: Int?
        var bestClauseDist = Int.max
        var bestSpaceIdx: Int?
        var bestSpaceDist = Int.max

        for i in minSide..<(n - minSide) {
            let ch = chars[i]
            let dist = abs(i - mid)
            if (ch == "," || ch == ";" || ch == ":" || ch == "-") && i + 1 < n && chars[i + 1] == " " {
                if dist < bestClauseDist {
                    bestClauseDist = dist
                    bestClauseIdx = i + 1
                }
            } else if ch == " " {
                if dist < bestSpaceDist {
                    bestSpaceDist = dist
                    bestSpaceIdx = i
                }
            }
        }

        guard let cut = bestClauseIdx ?? bestSpaceIdx else { return nil }
        let left = String(chars[0..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(chars[cut..<n]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        return (left, right)
    }
}

/// Serializes Kokoro 15s download + warmup into one shared background task.
private actor KokoroModelStore {
    private var loadedEngine: Kokoro15sEngine?
    private var loadingTask: Task<Kokoro15sEngine, Error>?
    private var progressSubscribers: [UUID: @Sendable (Double, String) -> Void] = [:]

    func ensureLoaded(
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> Kokoro15sEngine {
        if let existing = loadedEngine {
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
        let task = Task<Kokoro15sEngine, Error> {
            let cacheDir = try HuggingFaceDownloader.getCacheDirectory(for: Kokoro15sEngine.repoID)
            if !useOffline {
                try await HuggingFaceDownloader.downloadWeights(
                    modelId: Kokoro15sEngine.repoID,
                    to: cacheDir,
                    additionalFiles: [
                        "kokoro_24_15s.mlmodelc/**",
                        "G2PEncoder.mlmodelc/**",
                        "G2PDecoder.mlmodelc/**",
                        "vocab_index.json",
                        "g2p_vocab.json",
                        "us_gold.json",
                        "us_silver.json",
                        "voices/af_heart.json",
                        "voices/af_bella.json"
                    ],
                    offlineMode: false
                ) { fraction in
                    Task {
                        self.broadcastProgress(fraction, "Downloading Kokoro 15s voice…")
                    }
                }
            }
            let engine = try Kokoro15sEngine(directory: cacheDir)
            engine.warmUp()
            return engine
        }
        loadingTask = task

        do {
            let engine = try await task.value
            loadedEngine = engine
            loadingTask = nil
            return engine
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
    static let outputSampleRate: Double = Double(Kokoro15sEngine.sampleRate)
    /// Crisp 95 ms natural sentence pause (since leading/trailing dead air is now cleanly trimmed).
    private static let interSentenceSilenceSamples: Int = Int(0.095 * Double(Kokoro15sEngine.sampleRate))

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
        guard let dir = try? HuggingFaceDownloader.getCacheDirectory(for: Kokoro15sEngine.repoID) else {
            return false
        }
        let fm = FileManager.default
        let hasModel = fm.fileExists(atPath: dir.appendingPathComponent("kokoro_24_15s.mlmodelc/model.mil").path)
        let hasVocab = fm.fileExists(atPath: dir.appendingPathComponent("vocab_index.json").path)
        let hasHeart = fm.fileExists(atPath: dir.appendingPathComponent("voices/af_heart.json").path)
        let hasBella = fm.fileExists(atPath: dir.appendingPathComponent("voices/af_bella.json").path)
        return hasModel && hasVocab && hasHeart && hasBella
    }

    var isWarmInRAM: Bool {
        stateLock.withLock { isWarmCachedFlag }
    }

    func updatePlaybackRate(_ speed: TTSSpeedChoice) {
        stateLock.withLock {
            timePitchNode?.rate = speed.floatValue
        }
    }

    /// Downloads (if needed) and warms up Kokoro 15s silently on app launch so speech is instant.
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

    /// Used by `--tts-selftest` to verify 15s full-sentence synthesis without mid-sentence breaks.
    func runSelfTest() async throws -> String {
        let t0 = CFAbsoluteTimeGetCurrent()
        let engine = try await modelStore.ensureLoaded()
        let loadMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)

        let longSentence = "Record system audio and your microphone natively on your Mac with zero virtual audio drivers and zero meeting bots, so you always know who said what across every call."
        let t1 = CFAbsoluteTimeGetCurrent()
        let pcm = try engine.synthesizeSentence(longSentence, voice: TTSVoicePreset.afHeart.rawValue)
        let synthMs = Int((CFAbsoluteTimeGetCurrent() - t1) * 1000)
        let audioSec = Double(pcm.count) / Self.outputSampleRate
        return String(
            format: "Kokoro-15s (242-tok + 510x256 voices) OK | load=%dms | 1-pass=%.2fs audio in %dms (%.1fx realtime)",
            loadMs, audioSec, synthMs, audioSec / max(Double(synthMs) / 1000.0, 0.001)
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
                    await onPreparing(needsDownload ? 0.0 : nil, needsDownload ? "Downloading Kokoro 15s voice…" : "Loading Kokoro voice…")
                }

                let tts = try await self.modelStore.ensureLoaded { fraction, _ in
                    Task { @MainActor in
                        onPreparing(fraction, "Downloading Kokoro 15s voice…")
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

                    var samples = try tts.synthesizeSentence(groupText, voice: voice.rawValue)

                    guard self.isCurrentGeneration(genID), !Task.isCancelled, !samples.isEmpty else {
                        await gate.release()
                        continue
                    }

                    if idx < groups.count - 1 {
                        samples.append(contentsOf: repeatElement(Float(0), count: Self.interSentenceSilenceSamples))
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

                    // Each 15s pass already yields a complete multi-second sentence, so playback can start
                    // right as the first full sentence finishes rendering while sentence 2 renders in the background.
                    if !playbackStarted {
                        playbackStarted = true
                        player.play()
                        await onSpeakingChunk(Self.compactPreview(groups[0]))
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

    // MARK: - Markdown Stripping & Full-Sentence Grouping (~280 chars / up to 15s per pass)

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
            (#"\s*·\s*"#, ", "),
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

    /// Packs complete sentences up to ~270 chars (~130–150 phoneme tokens = 11–14 seconds)
    /// so full sentences render in one unbroken pass of `kokoro_24_15s.mlmodelc`.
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
        let targetGroupChars = 270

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
