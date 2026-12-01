import AudioCommon
import AVFoundation
import Foundation
import MossTranscribe

struct StitchedTranscriptionResult: Sendable {
    let plainText: String
    let rawOutput: String
    let segments: [TranscriptSegmentRecord]
    let durationSeconds: Double
    let processingSeconds: Double
    let hadAudibleSpeech: Bool

    var realtimeThroughput: Double {
        processingSeconds > 0 ? durationSeconds / processingSeconds : 0
    }
}

/// Serializes background MOSS inference across rolling 30-minute windows while live capture continues.
actor RollingTranscriptionCoordinator {
    private let mossService: MossEngineService
    private let choice: MossPrecisionChoice
    private let stitcher = SpeakerContinuityStitcher()
    private var pendingTasks: [Task<Void, Error>] = []
    private(set) var completedWindowsCount: Int = 0
    private var sawAnySpeech: Bool = false

    init(mossService: MossEngineService, choice: MossPrecisionChoice) {
        self.mossService = mossService
        self.choice = choice
    }

    func enqueue(
        slice: AudioWindowSlice,
        onStatus: @escaping @Sendable (Double?, String) -> Void
    ) {
        let previousTask = pendingTasks.last
        let task = Task {
            if let previousTask {
                _ = try? await previousTask.value
            }
            try await self.processSlice(slice, onStatus: onStatus)
        }
        pendingTasks.append(task)
    }

    private func processSlice(
        _ slice: AudioWindowSlice,
        onStatus: @escaping @Sendable (Double?, String) -> Void
    ) async throws {
        let sampleRate = MossMLXModel.inputSampleRate
        guard AudioSignalGate.hasAudibleSpeech(slice.samples, sampleRate: sampleRate) else {
            completedWindowsCount += 1
            return
        }

        sawAnySpeech = true
        let rangeText = "\(TranscriptSegmentRecord.formatTimestamp(slice.startOffsetSeconds))–\(TranscriptSegmentRecord.formatTimestamp(slice.startOffsetSeconds + slice.durationSeconds))"
        onStatus(nil, "Transcribing window #\(slice.windowIndex + 1) (\(rangeText))…")

        let transcription = try await mossService.transcribeSamples(
            slice.samples,
            sampleRate: sampleRate,
            choice: choice
        ) { fraction, msg in
            onStatus(fraction, msg)
        }

        stitcher.integrate(transcription: transcription, slice: slice)
        completedWindowsCount += 1
    }

    func finish(totalDurationSeconds: Double) async throws -> StitchedTranscriptionResult {
        for task in pendingTasks {
            try await task.value
        }
        pendingTasks.removeAll()

        return StitchedTranscriptionResult(
            plainText: stitcher.combinedPlainText,
            rawOutput: stitcher.combinedRawOutput,
            segments: stitcher.segments,
            durationSeconds: totalDurationSeconds,
            processingSeconds: stitcher.totalProcessingSeconds,
            hadAudibleSpeech: sawAnySpeech && !stitcher.plainTextIsEmpty
        )
    }
}

private extension SpeakerContinuityStitcher {
    var plainTextIsEmpty: Bool {
        segments.isEmpty
    }
}

final class MossEngineService: @unchecked Sendable {
    private static let requiredFiles = [
        "config.json",
        "audio_encoder.safetensors",
        "decoder.safetensors",
        "processor_config.json",
        "preprocessor_config.json",
        "generation_config.json",
        "tokenizer.json",
        "tokenizer_config.json"
    ]

    private let lock = NSLock()
    private var loadedModel: MossMLXModel?
    private var loadedVariant: MossPrecisionChoice?

    static func mlxVariant(for choice: MossPrecisionChoice) -> MossMLXVariant {
        switch choice {
        case .int5:
            return .int5
        case .int8:
            return .int8
        }
    }

    static func isCachedLocally(_ choice: MossPrecisionChoice) -> Bool {
        let modelId = mlxVariant(for: choice).modelId
        guard let dir = try? HuggingFaceDownloader.getCacheDirectory(for: modelId) else {
            return false
        }
        return requiredFiles.allSatisfy { file in
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path)
        }
    }

    var currentLoadedVariant: MossPrecisionChoice? {
        lock.withLock { loadedVariant }
    }

    private func cachedModelIfMatching(_ choice: MossPrecisionChoice) -> MossMLXModel? {
        lock.withLock {
            if let existing = loadedModel, loadedVariant == choice {
                return existing
            }
            return nil
        }
    }

    private func storeLoadedModel(_ model: MossMLXModel, choice: MossPrecisionChoice) {
        lock.withLock {
            loadedModel = model
            loadedVariant = choice
        }
    }

    func ensureLoaded(
        choice: MossPrecisionChoice,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> MossMLXModel {
        if let existing = cachedModelIfMatching(choice) {
            return existing
        }

        let variant = Self.mlxVariant(for: choice)
        let cached = Self.isCachedLocally(choice)

        let model: MossMLXModel
        if cached, let localDir = try? HuggingFaceDownloader.getCacheDirectory(for: variant.modelId) {
            // Bypass HuggingFaceDownloader & URLSession completely when weights exist on disk
            model = try await MossMLXModel.fromDirectory(
                localDir,
                modelId: variant.modelId,
                progressHandler: { fraction, message in
                    onProgress(fraction, message)
                }
            )
        } else {
            model = try await MossMLXModel.fromPretrained(
                variant: variant,
                offlineMode: false,
                progressHandler: { fraction, message in
                    onProgress(fraction, message)
                }
            )
        }

        onProgress(0.98, "Warming up Apple Silicon Metal kernels...")
        try await Task.detached(priority: .userInitiated) {
            try model.warmUp()
        }.value

        storeLoadedModel(model, choice: choice)

        onProgress(1.0, "MOSS \(choice.rawValue.uppercased()) ready (offline)")
        return model
    }

    func transcribeSamples(
        _ samples: [Float],
        sampleRate: Int,
        choice: MossPrecisionChoice,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> MossTranscription {
        let model = try await ensureLoaded(choice: choice, onProgress: onProgress)
        let durationSeconds = Double(samples.count) / Double(max(sampleRate, 1))
        let dynamicMaxTokens = min(16_384, max(2_048, Int(durationSeconds * 28.0) + 1_024))
        let options = MossMLXDecodingOptions(
            maxTokens: dynamicMaxTokens,
            encoderBatchSize: 4,
            prefillChunkSize: 512,
            kvCachePrecision: .float16
        )

        onProgress(1.0, "Transcribing & diarizing (\(TranscriptSegmentRecord.formatTimestamp(durationSeconds)))…")
        return try await Task.detached(priority: .userInitiated) {
            try model.transcribeDetailed(
                audio: samples,
                sampleRate: sampleRate,
                options: options
            )
        }.value
    }

    /// Streams arbitrarily long audio files (including 10+ hour recordings) in bounded 15-second read blocks,
    /// slicing into 30-minute MOSS windows with 60-second overlap speaker stitching.
    func transcribeAudioFileStreaming(
        url: URL,
        choice: MossPrecisionChoice,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> StitchedTranscriptionResult {
        _ = try await ensureLoaded(choice: choice, onProgress: onProgress)

        let targetRate = MossMLXModel.inputSampleRate
        let approxTotalSeconds: Double = {
            guard let file = try? AVAudioFile(forReading: url),
                  file.processingFormat.sampleRate > 0 else { return 0 }
            return Double(file.length) / file.processingFormat.sampleRate
        }()

        let accumulator = RollingWindowAccumulator(sampleRate: targetRate)
        let stitcher = SpeakerContinuityStitcher()
        var sawSpeech = false

        let stream = AudioFileLoader.stream(
            url: url,
            options: AudioFileStreamOptions(
                targetSampleRate: targetRate,
                chunkDuration: 15.0,
                channelSelection: .mixAll,
                resampleQuality: .standard
            )
        )

        for try await chunk in stream {
            let readySlices = accumulator.append(chunk.samples)
            for slice in readySlices {
                let frac = approxTotalSeconds > 0
                    ? min(0.95, slice.startOffsetSeconds / approxTotalSeconds)
                    : 0.5
                let span = "\(TranscriptSegmentRecord.formatTimestamp(slice.startOffsetSeconds))–\(TranscriptSegmentRecord.formatTimestamp(slice.startOffsetSeconds + slice.durationSeconds))"

                if AudioSignalGate.hasAudibleSpeech(slice.samples, sampleRate: targetRate) {
                    sawSpeech = true
                    onProgress(frac, "Transcribing window #\(slice.windowIndex + 1) (\(span))…")
                    let res = try await transcribeSamples(
                        slice.samples,
                        sampleRate: targetRate,
                        choice: choice
                    ) { _, _ in }
                    stitcher.integrate(transcription: res, slice: slice)
                } else {
                    onProgress(frac, "Skipping silent window #\(slice.windowIndex + 1) (\(span))…")
                }
            }
        }

        if let tail = accumulator.flushFinal() {
            let span = "\(TranscriptSegmentRecord.formatTimestamp(tail.startOffsetSeconds))–\(TranscriptSegmentRecord.formatTimestamp(tail.startOffsetSeconds + tail.durationSeconds))"
            if AudioSignalGate.hasAudibleSpeech(tail.samples, sampleRate: targetRate) {
                sawSpeech = true
                onProgress(0.96, "Transcribing final window #\(tail.windowIndex + 1) (\(span))…")
                let res = try await transcribeSamples(
                    tail.samples,
                    sampleRate: targetRate,
                    choice: choice
                ) { _, _ in }
                stitcher.integrate(transcription: res, slice: tail)
            }
        }

        let totalDur = accumulator.totalDurationSeconds
        onProgress(1.0, "Completed \(TranscriptSegmentRecord.formatTimestamp(totalDur))")

        return StitchedTranscriptionResult(
            plainText: stitcher.combinedPlainText,
            rawOutput: stitcher.combinedRawOutput,
            segments: stitcher.segments,
            durationSeconds: totalDur,
            processingSeconds: stitcher.totalProcessingSeconds,
            hadAudibleSpeech: sawSpeech && !stitcher.segments.isEmpty
        )
    }
}
