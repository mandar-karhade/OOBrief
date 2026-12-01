import AVFoundation
import AudioCommon
import AudioToolbox
import Foundation

struct StoppedCaptureSummary {
    let durationSeconds: Double
    let savedAudioURL: URL?
    let finalSlice: AudioWindowSlice?
    let hadSilentSystemTapWarning: Bool
}

/// Streams 16 kHz mono Float32 PCM chunks incrementally to `.m4a` (AAC) or `.wav` on disk
/// so 10+ hour recordings use zero unbounded memory and ~16 MB/hour on disk.
private final class StreamingAudioFileWriter {
    let url: URL
    private var audioFile: AVAudioFile?
    private let pcmFormat: AVAudioFormat

    init(directory: URL, policy: AudioStoragePolicy) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let ext = (policy == .compressedM4A) ? "m4a" : "wav"
        self.url = directory.appendingPathComponent("yaplite-\(stamp).\(ext)")

        guard let procFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(UnifiedAudioCaptureEngine.targetSampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw NSError(
                domain: "YapLite.AudioWriter",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Unable to create 16 kHz Float32 format"]
            )
        }
        self.pcmFormat = procFormat

        if policy == .compressedM4A {
            let primarySettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: UnifiedAudioCaptureEngine.targetSampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000
            ]
            if let file = try? AVAudioFile(
                forWriting: url,
                settings: primarySettings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            ) {
                self.audioFile = file
            } else {
                let fallbackSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: UnifiedAudioCaptureEngine.targetSampleRate,
                    AVNumberOfChannelsKey: 1
                ]
                self.audioFile = try AVAudioFile(
                    forWriting: url,
                    settings: fallbackSettings,
                    commonFormat: .pcmFormatFloat32,
                    interleaved: false
                )
            }
        } else {
            let wavSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: UnifiedAudioCaptureEngine.targetSampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            self.audioFile = try AVAudioFile(
                forWriting: url,
                settings: wavSettings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        }
    }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty, let audioFile else { return }
        let frameCount = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount) else {
            return
        }
        buffer.frameLength = frameCount
        samples.withUnsafeBufferPointer { ptr in
            buffer.floatChannelData![0].update(from: ptr.baseAddress!, count: samples.count)
        }
        try? audioFile.write(from: buffer)
    }

    func close() {
        audioFile = nil
    }
}

final class UnifiedAudioCaptureEngine {
    static let targetSampleRate = 16_000

    private let lock = NSLock()
    private let spoolQueue = DispatchQueue(label: "io.github.mandar-karhade.yaplite.audio-spool", qos: .userInitiated)
    private var spoolTimer: DispatchSourceTimer?

    private var audioIO: AudioIO?
    private var systemTap: SystemAudioTap?

    private var activeMode: CaptureSourceMode = .systemAndMic
    private var isCapturing = false
    private var startTimestamp: CFAbsoluteTime = 0

    // Short staging FIFOs drained every ~250ms into disk + rolling 30-min window
    private var pendingMic: [Float] = []
    private var pendingSys: [Float] = []
    private var totalEmittedSamples: Int64 = 0

    private var fileWriter: StreamingAudioFileWriter?
    private var windowAccumulator: RollingWindowAccumulator?
    private var onWindowReady: ((AudioWindowSlice) -> Void)?

    private var latestMicLevel: Float = 0
    private var latestSystemLevel: Float = 0

    var currentLevels: (mic: Float, system: Float, elapsed: Double) {
        lock.lock()
        let running = isCapturing
        let started = startTimestamp
        let mic = latestMicLevel
        let sys = latestSystemLevel
        lock.unlock()

        let elapsed = running ? max(0, CFAbsoluteTimeGetCurrent() - started) : 0
        return (mic, sys, elapsed)
    }

    var systemTapStats: (framesCaptured: UInt64, nonSilentFrames: UInt64) {
        lock.lock()
        let tap = systemTap
        lock.unlock()
        guard let tap else { return (0, 0) }
        return (tap.framesCaptured, tap.nonSilentFrames)
    }

    func start(
        mode: CaptureSourceMode,
        storagePolicy: AudioStoragePolicy,
        saveDirectory: URL,
        enableEchoCancellation: Bool,
        onRollingWindow: @escaping (AudioWindowSlice) -> Void
    ) throws {
        stopAndDiscard()

        let writer: StreamingAudioFileWriter?
        if storagePolicy == .ramOnly {
            writer = nil
        } else {
            writer = try StreamingAudioFileWriter(directory: saveDirectory, policy: storagePolicy)
        }

        let accumulator = RollingWindowAccumulator(sampleRate: Self.targetSampleRate)

        lock.lock()
        activeMode = mode
        pendingMic.removeAll(keepingCapacity: true)
        pendingSys.removeAll(keepingCapacity: true)
        totalEmittedSamples = 0
        latestMicLevel = 0
        latestSystemLevel = 0
        startTimestamp = CFAbsoluteTimeGetCurrent()
        isCapturing = true
        self.fileWriter = writer
        self.windowAccumulator = accumulator
        self.onWindowReady = onRollingWindow
        lock.unlock()

        do {
            if mode.usesMicrophone {
                let io = AudioIO(
                    enableAEC: enableEchoCancellation && mode.usesSystemAudio,
                    playbackSampleRate: 24_000,
                    enablePlayback: false
                )
                try io.startMicrophone(targetSampleRate: Self.targetSampleRate) { [weak self] chunk in
                    self?.appendMicSamples(chunk)
                }
                lock.lock()
                audioIO = io
                lock.unlock()
            }

            if mode.usesSystemAudio {
                let tap = try startSystemTapWithFallback()
                lock.lock()
                systemTap = tap
                lock.unlock()
            }

            startSpoolTimer()
        } catch {
            stopAndDiscard()
            throw error
        }
    }

    func stop() throws -> StoppedCaptureSummary {
        stopSpoolTimer()

        lock.lock()
        let wasCapturing = isCapturing
        let mode = activeMode
        let tap = systemTap
        let io = audioIO
        isCapturing = false
        systemTap = nil
        audioIO = nil
        latestMicLevel = 0
        latestSystemLevel = 0
        lock.unlock()

        let tapFrames = tap?.framesCaptured ?? 0
        let tapNonSilent = tap?.nonSilentFrames ?? 0
        tap?.stop()
        io?.stopMicrophone()

        guard wasCapturing else {
            throw NSError(
                domain: "YapLite.Capture",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Capture was not active."]
            )
        }

        // Perform final drain & file close synchronously on spoolQueue
        var summary: StoppedCaptureSummary?
        var stopError: Error?

        spoolQueue.sync {
            let tailChunk = self.drainStagedSamples(isFinalFlush: true)
            if !tailChunk.isEmpty {
                self.fileWriter?.append(tailChunk)
                if let slices = self.windowAccumulator?.append(tailChunk) {
                    for slice in slices {
                        self.onWindowReady?(slice)
                    }
                }
            }

            let savedURL = self.fileWriter?.url
            self.fileWriter?.close()
            self.fileWriter = nil

            let totalSec = self.windowAccumulator?.totalDurationSeconds ?? 0
            let finalSlice = self.windowAccumulator?.flushFinal()
            self.windowAccumulator = nil
            self.onWindowReady = nil

            if totalSec < 0.25 {
                if let savedURL {
                    try? FileManager.default.removeItem(at: savedURL)
                }
                stopError = NSError(
                    domain: "YapLite.Capture",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Recording was too short (< 0.25s)."]
                )
                return
            }

            let silentTapWarning = mode.usesSystemAudio && tapFrames > 8_000 && tapNonSilent == 0
            summary = StoppedCaptureSummary(
                durationSeconds: totalSec,
                savedAudioURL: savedURL,
                finalSlice: finalSlice,
                hadSilentSystemTapWarning: silentTapWarning
            )
        }

        if let stopError {
            throw stopError
        }
        return summary!
    }

    func stopAndDiscard() {
        stopSpoolTimer()

        lock.lock()
        isCapturing = false
        let tap = systemTap
        let io = audioIO
        systemTap = nil
        audioIO = nil
        pendingMic.removeAll(keepingCapacity: false)
        pendingSys.removeAll(keepingCapacity: false)
        latestMicLevel = 0
        latestSystemLevel = 0
        lock.unlock()

        tap?.stop()
        io?.stopMicrophone()

        spoolQueue.sync {
            let url = self.fileWriter?.url
            self.fileWriter?.close()
            self.fileWriter = nil
            if let url {
                try? FileManager.default.removeItem(at: url)
            }
            self.windowAccumulator = nil
            self.onWindowReady = nil
        }
    }

    // MARK: - Spooling & Continuous Mixing

    private func startSpoolTimer() {
        let timer = DispatchSource.makeTimerSource(queue: spoolQueue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let mixed = self.drainStagedSamples(isFinalFlush: false)
            guard !mixed.isEmpty else { return }
            self.fileWriter?.append(mixed)
            if let slices = self.windowAccumulator?.append(mixed) {
                for slice in slices {
                    self.onWindowReady?(slice)
                }
            }
        }
        spoolTimer = timer
        timer.resume()
    }

    private func stopSpoolTimer() {
        spoolTimer?.cancel()
        spoolTimer = nil
    }

    private func drainStagedSamples(isFinalFlush: Bool) -> [Float] {
        let now = CFAbsoluteTimeGetCurrent()

        lock.lock()
        defer { lock.unlock() }

        switch activeMode {
        case .micOnly:
            guard !pendingMic.isEmpty else { return [] }
            let out = pendingMic
            pendingMic.removeAll(keepingCapacity: true)
            totalEmittedSamples += Int64(out.count)
            return out

        case .systemOnly:
            let elapsed = max(0, now - startTimestamp)
            let expectedTotal = Int64(elapsed * Double(Self.targetSampleRate))
            var out: [Float] = []
            if !pendingSys.isEmpty {
                out = pendingSys
                pendingSys.removeAll(keepingCapacity: true)
            } else {
                // If no app is playing audio, CoreAudio tap pauses callbacks; pad silence to keep real-time clock
                let deficit = Int(expectedTotal - totalEmittedSamples)
                if deficit >= Self.targetSampleRate / 2 || (isFinalFlush && deficit > 0) {
                    out = [Float](repeating: 0, count: deficit)
                }
            }
            totalEmittedSamples += Int64(out.count)
            return out

        case .systemAndMic:
            guard !pendingMic.isEmpty || (isFinalFlush && !pendingSys.isEmpty) else {
                return []
            }
            let count = isFinalFlush ? max(pendingMic.count, pendingSys.count) : pendingMic.count
            guard count > 0 else { return [] }

            var out = [Float](repeating: 0, count: count)
            let micTake = min(count, pendingMic.count)
            let sysTake = min(count, pendingSys.count)

            for i in 0..<count {
                let m: Float = i < micTake ? pendingMic[i] : 0
                let s: Float = i < sysTake ? pendingSys[i] : 0
                out[i] = Float(tanh(Double(m + s)))
            }

            if micTake > 0 { pendingMic.removeFirst(micTake) }
            if sysTake > 0 { pendingSys.removeFirst(sysTake) }
            totalEmittedSamples += Int64(count)
            return out
        }
    }

    // MARK: - Hardware Callbacks

    private func startSystemTapWithFallback() throws -> SystemAudioTap {
        let primaryTap = SystemAudioTap(excludeCurrentProcess: true)
        do {
            try primaryTap.start(targetSampleRate: Self.targetSampleRate) { [weak self] chunk in
                self?.appendSystemSamples(chunk)
            }
            return primaryTap
        } catch SystemAudioTapError.processTranslationFailed {
            let fallbackTap = SystemAudioTap(excludeCurrentProcess: false)
            try fallbackTap.start(targetSampleRate: Self.targetSampleRate) { [weak self] chunk in
                self?.appendSystemSamples(chunk)
            }
            return fallbackTap
        }
    }

    private func appendMicSamples(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }
        let rms = Self.rmsLevel(chunk)

        lock.lock()
        defer { lock.unlock() }
        guard isCapturing else { return }
        pendingMic.append(contentsOf: chunk)
        latestMicLevel = rms
    }

    private func appendSystemSamples(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }
        let rms = Self.rmsLevel(chunk)

        lock.lock()
        defer { lock.unlock() }
        guard isCapturing else { return }

        if activeMode == .systemAndMic {
            // If system audio just resumed after silence while pendingMic has un-drained frames, align within the 250ms window
            let targetLead = max(0, pendingMic.count - chunk.count)
            if pendingSys.isEmpty && targetLead > Self.targetSampleRate / 10 {
                pendingSys.append(contentsOf: repeatElement(0, count: targetLead))
            }
            // Cap jitter buffer to 1.5s so clock skew over 10 hours can never accumulate unbounded latency
            let maxJitterSamples = Int(Double(Self.targetSampleRate) * 1.5)
            if pendingSys.count > maxJitterSamples {
                pendingSys.removeFirst(pendingSys.count - maxJitterSamples)
            }
        } else if activeMode == .systemOnly {
            let now = CFAbsoluteTimeGetCurrent()
            let expectedTotal = Int64(max(0, now - startTimestamp) * Double(Self.targetSampleRate))
            let currentTotal = totalEmittedSamples + Int64(pendingSys.count) + Int64(chunk.count)
            let gap = Int(expectedTotal - currentTotal)
            if gap > Self.targetSampleRate / 8 {
                pendingSys.append(contentsOf: repeatElement(0, count: gap))
            }
        }

        pendingSys.append(contentsOf: chunk)
        latestSystemLevel = rms
    }

    private static func rmsLevel(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return min(1.0, (sum / Float(samples.count)).squareRoot() * 3.2)
    }
}
