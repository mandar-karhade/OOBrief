import Foundation
import MossTranscribe

/// Signal checks, silence-aware window splitting, and refusal filtering for MOSS.
enum AudioSignalGate {
    /// Returns true when the buffer contains enough audible energy to warrant running MOSS.
    /// Prevents pure-zero / muted-mic buffers from making Qwen hallucinate chat refusals.
    static func hasAudibleSpeech(
        _ samples: [Float],
        sampleRate: Int,
        amplitudeThreshold: Float = 0.0025,
        minimumActiveSeconds: Double = 0.18
    ) -> Bool {
        guard !samples.isEmpty, sampleRate > 0 else { return false }
        let requiredActiveSamples = max(1, Int(Double(sampleRate) * minimumActiveSeconds))
        var activeCount = 0
        var peak: Float = 0

        // Stride by 4 for fast O(N/4) scan even on 30-minute windows
        let step = 4
        let scaledRequired = max(1, requiredActiveSamples / step)
        var idx = 0
        while idx < samples.count {
            let mag = abs(samples[idx])
            if mag > peak { peak = mag }
            if mag >= amplitudeThreshold {
                activeCount += 1
                if activeCount >= scaledRequired && peak >= 0.004 {
                    return true
                }
            }
            idx += step
        }
        return activeCount >= scaledRequired && peak >= 0.004
    }

    /// Detects base-model Qwen refusal hallucinations that MOSS can emit on near-empty noise.
    static func isModelRefusalHallucination(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.contains("qwen-omni") || lower.contains("qwen-1 model") {
            return true
        }
        if (lower.contains("i'm sorry, i can't assist") || lower.contains("i cannot assist with that request"))
            && (lower.contains("language model") || lower.contains("right information") || lower.count < 240)
        {
            return true
        }
        return false
    }

    /// Searches the tail of a long audio buffer for the quietest ~0.35s valley so we don't slice mid-word.
    static func findSilenceCutIndex(
        in samples: [Float],
        targetCutSample: Int,
        sampleRate: Int,
        searchBackSeconds: Double = 45.0
    ) -> Int {
        let clampedTarget = min(samples.count, max(1, targetCutSample))
        let windowLen = max(1, Int(Double(sampleRate) * 0.35))
        let searchSpan = Int(Double(sampleRate) * searchBackSeconds)
        let searchStart = max(0, clampedTarget - searchSpan)

        guard clampedTarget - searchStart > windowLen * 2 else {
            return clampedTarget
        }

        let hop = max(1, windowLen / 2)
        var bestCenter = clampedTarget
        var lowestEnergy = Float.greatestFiniteMagnitude

        var pos = searchStart
        while pos + windowLen <= clampedTarget {
            var sumSq: Float = 0
            var i = pos
            let end = pos + windowLen
            while i < end {
                let v = samples[i]
                sumSq += v * v
                i += 4
            }
            if sumSq < lowestEnergy {
                lowestEnergy = sumSq
                bestCenter = pos + windowLen / 2
            }
            pos += hop
        }
        return bestCenter
    }
}

/// One bounded window of audio ready for single-pass MOSS inference.
struct AudioWindowSlice: Sendable {
    let windowIndex: Int
    let samples: [Float]
    /// Global timestamp (in seconds from start of recording) of `samples[0]`.
    let startOffsetSeconds: Double
    /// How many leading seconds of `samples` overlap with the end of the previous window.
    let overlapSeconds: Double

    var durationSeconds: Double {
        Double(samples.count) / 16_000.0
    }
}

/// Accumulates streaming 16 kHz mono samples into bounded ~30-minute windows with 60-second overlap,
/// keeping memory flat (~115 MB per window) across 10+ hour recordings or file imports.
final class RollingWindowAccumulator {
    static let defaultWindowSeconds: Double = 30.0 * 60.0 // 30 minutes (22,500 audio tokens — fast & low RAM)
    static let defaultOverlapSeconds: Double = 60.0       // 60 seconds overlap for speaker-ID stitching

    let sampleRate: Int
    let windowSamplesTarget: Int
    let overlapSamplesTarget: Int

    private var buffer: [Float] = []
    private var bufferStartSampleIndex: Int64 = 0
    private var totalAppendedSamples: Int64 = 0
    private var nextWindowIndex: Int = 0

    init(
        sampleRate: Int = 16_000,
        windowSeconds: Double = RollingWindowAccumulator.defaultWindowSeconds,
        overlapSeconds: Double = RollingWindowAccumulator.defaultOverlapSeconds
    ) {
        self.sampleRate = sampleRate
        self.windowSamplesTarget = Int(windowSeconds * Double(sampleRate))
        self.overlapSamplesTarget = Int(overlapSeconds * Double(sampleRate))
    }

    var totalDurationSeconds: Double {
        Double(totalAppendedSamples) / Double(max(sampleRate, 1))
    }

    /// Appends samples and returns any completed 30-minute window slices ready for inference.
    func append(_ samples: [Float]) -> [AudioWindowSlice] {
        guard !samples.isEmpty else { return [] }
        buffer.append(contentsOf: samples)
        totalAppendedSamples += Int64(samples.count)

        var ready: [AudioWindowSlice] = []
        while buffer.count >= windowSamplesTarget {
            let cutIndex = AudioSignalGate.findSilenceCutIndex(
                in: buffer,
                targetCutSample: windowSamplesTarget,
                sampleRate: sampleRate
            )
            let sliceSamples = Array(buffer[0..<cutIndex])
            let startSec = Double(bufferStartSampleIndex) / Double(sampleRate)
            let overlapSec = nextWindowIndex == 0 ? 0.0 : Double(overlapSamplesTarget) / Double(sampleRate)

            ready.append(
                AudioWindowSlice(
                    windowIndex: nextWindowIndex,
                    samples: sliceSamples,
                    startOffsetSeconds: startSec,
                    overlapSeconds: overlapSec
                )
            )
            nextWindowIndex += 1

            // Retain the trailing `overlapSamplesTarget` samples so the next window overlaps by 60s
            let retainStart = max(0, cutIndex - overlapSamplesTarget)
            buffer.removeFirst(retainStart)
            bufferStartSampleIndex += Int64(retainStart)
        }
        return ready
    }

    /// Emits the final partial tail window when recording or file streaming finishes.
    func flushFinal() -> AudioWindowSlice? {
        guard !buffer.isEmpty else { return nil }
        // If we already emitted at least one window and the remaining tail is purely the already-covered overlap, skip
        if nextWindowIndex > 0 && buffer.count <= overlapSamplesTarget + sampleRate / 2 {
            buffer.removeAll(keepingCapacity: false)
            return nil
        }

        let startSec = Double(bufferStartSampleIndex) / Double(sampleRate)
        let overlapSec = nextWindowIndex == 0 ? 0.0 : Double(overlapSamplesTarget) / Double(sampleRate)
        let slice = AudioWindowSlice(
            windowIndex: nextWindowIndex,
            samples: buffer,
            startOffsetSeconds: startSec,
            overlapSeconds: overlapSec
        )
        nextWindowIndex += 1
        buffer.removeAll(keepingCapacity: false)
        return slice
    }
}

/// Stitches multi-window MOSS outputs into a single continuous 10+ hour timeline,
/// aligning anonymous per-window speaker labels (`S01`, `S02`) across 60-second overlaps.
final class SpeakerContinuityStitcher {
    private(set) var segments: [TranscriptSegmentRecord] = []
    private(set) var rawChunks: [String] = []
    private(set) var totalProcessingSeconds: Double = 0
    private var highestSpeakerNumber: Int = 0

    func integrate(
        transcription: MossTranscription,
        slice: AudioWindowSlice
    ) {
        totalProcessingSeconds += transcription.metrics.totalSeconds

        let cleanedText = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedText.isEmpty, !AudioSignalGate.isModelRefusalHallucination(cleanedText) else {
            return
        }

        rawChunks.append(transcription.rawText)

        // Shift window-local timestamps to global recording timeline
        let shifted: [TranscriptSegmentRecord]
        if transcription.segments.isEmpty {
            shifted = [
                TranscriptSegmentRecord(
                    startTime: slice.startOffsetSeconds,
                    endTime: slice.startOffsetSeconds + slice.durationSeconds,
                    speakerId: "S01",
                    text: cleanedText
                )
            ]
        } else {
            shifted = transcription.segments.compactMap { seg in
                let trimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !AudioSignalGate.isModelRefusalHallucination(trimmed) else {
                    return nil
                }
                return TranscriptSegmentRecord(
                    startTime: slice.startOffsetSeconds + seg.startTime,
                    endTime: slice.startOffsetSeconds + seg.endTime,
                    speakerId: seg.speaker,
                    text: trimmed
                )
            }
        }

        guard !shifted.isEmpty else { return }

        // First window with speech establishes the canonical speaker numbering
        if segments.isEmpty || slice.overlapSeconds <= 0 {
            var localMap: [String: String] = [:]
            for var seg in shifted {
                if let mapped = localMap[seg.speakerId] {
                    seg.speakerId = mapped
                } else {
                    highestSpeakerNumber += 1
                    let canonical = String(format: "S%02d", highestSpeakerNumber)
                    localMap[seg.speakerId] = canonical
                    seg.speakerId = canonical
                }
                segments.append(seg)
            }
            return
        }

        // Subsequent window: match local speaker IDs against global speaker IDs in [overlapStart, overlapEnd]
        let overlapStart = slice.startOffsetSeconds
        let overlapEnd = slice.startOffsetSeconds + slice.overlapSeconds
        let seamTime = overlapStart + (slice.overlapSeconds * 0.5)

        let prevOverlap = segments.filter { $0.endTime > overlapStart && $0.startTime < overlapEnd }
        let newOverlap = shifted.filter { $0.endTime > overlapStart && $0.startTime < overlapEnd }

        var scoreMatrix: [(local: String, global: String, score: Double)] = []
        let localSpeakers = Array(Set(shifted.map(\.speakerId))).sorted()
        let globalCandidates = Array(Set(prevOverlap.map(\.speakerId))).sorted()

        for localSpk in localSpeakers {
            for globalSpk in globalCandidates {
                var overlapScore = 0.0
                for nSeg in newOverlap where nSeg.speakerId == localSpk {
                    for pSeg in prevOverlap where pSeg.speakerId == globalSpk {
                        let interStart = max(nSeg.startTime, pSeg.startTime)
                        let interEnd = min(nSeg.endTime, pSeg.endTime)
                        if interEnd > interStart {
                            overlapScore += (interEnd - interStart)
                            if Self.sharesWords(nSeg.text, pSeg.text) {
                                overlapScore += 1.5
                            }
                        }
                    }
                }
                if overlapScore >= 0.30 {
                    scoreMatrix.append((localSpk, globalSpk, overlapScore))
                }
            }
        }

        // Greedy bipartite assignment from strongest overlap score down
        scoreMatrix.sort { $0.score > $1.score }
        var speakerMap: [String: String] = [:]
        var usedGlobals = Set<String>()
        for entry in scoreMatrix {
            guard speakerMap[entry.local] == nil, !usedGlobals.contains(entry.global) else {
                continue
            }
            speakerMap[entry.local] = entry.global
            usedGlobals.insert(entry.global)
        }

        // Fallback when nobody spoke in the 60s overlap (e.g., single-speaker monologue with a pause)
        if speakerMap.isEmpty && localSpeakers.count == 1 && highestSpeakerNumber == 1 {
            speakerMap[localSpeakers[0]] = "S01"
        }

        for localSpk in localSpeakers where speakerMap[localSpk] == nil {
            highestSpeakerNumber += 1
            speakerMap[localSpk] = String(format: "S%02d", highestSpeakerNumber)
        }

        // Splice cleanly at the midpoint of the 60-second overlap so both sides have 30s of context
        segments.removeAll { seg in
            let mid = (seg.startTime + seg.endTime) * 0.5
            return mid >= seamTime
        }

        for var seg in shifted {
            let mid = (seg.startTime + seg.endTime) * 0.5
            guard mid >= seamTime else { continue }
            seg.speakerId = speakerMap[seg.speakerId] ?? seg.speakerId
            segments.append(seg)
        }
    }

    var combinedPlainText: String {
        segments.map(\.text).joined(separator: " ")
    }

    var combinedRawOutput: String {
        rawChunks.joined(separator: "\n")
    }

    private static func sharesWords(_ a: String, _ b: String) -> Bool {
        let tokensA = Set(a.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 3 })
        let tokensB = Set(b.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 3 })
        return !tokensA.isDisjoint(with: tokensB)
    }
}
