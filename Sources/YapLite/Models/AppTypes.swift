import Foundation
import Carbon

enum CaptureSourceMode: String, CaseIterable, Codable, Identifiable {
    case systemAndMic = "system_and_mic"
    case micOnly = "mic_only"
    case systemOnly = "system_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .systemAndMic:
            return "System Audio + Mic"
        case .micOnly:
            return "Microphone Only"
        case .systemOnly:
            return "System Audio Only"
        }
    }

    var subtitle: String {
        switch self {
        case .systemAndMic:
            return "Meetings & calls (no BlackHole needed)"
        case .micOnly:
            return "Fast voice dictation at cursor"
        case .systemOnly:
            return "Videos, podcasts & desktop playback"
        }
    }

    var symbolName: String {
        switch self {
        case .systemAndMic:
            return "person.2.wave.2.fill"
        case .micOnly:
            return "mic.fill"
        case .systemOnly:
            return "speaker.wave.2.fill"
        }
    }

    var compactBracketLabel: String {
        switch self {
        case .systemAndMic:
            return "[Sys+Mic]"
        case .micOnly:
            return "[Mic]"
        case .systemOnly:
            return "[Sys]"
        }
    }

    var usesMicrophone: Bool {
        self == .micOnly || self == .systemAndMic
    }

    var usesSystemAudio: Bool {
        self == .systemOnly || self == .systemAndMic
    }
}

enum AudioStoragePolicy: String, CaseIterable, Codable, Identifiable {
    case compressedM4A = "compressed_m4a"
    case ramOnly = "ram_only"
    case losslessWAV = "lossless_wav"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compressedM4A:
            return "Compressed AAC .m4a (~16 MB/hr — Recommended)"
        case .ramOnly:
            return "Don't Save Audio Files (0 MB — Transcripts Only)"
        case .losslessWAV:
            return "Lossless 16 kHz .wav (~115 MB/hr)"
        }
    }
}

enum PasteBehavior: String, CaseIterable, Codable, Identifiable {
    case autoSmart = "auto_smart"
    case plainText = "plain_text"
    case speakerLabeled = "speaker_labeled"
    case copyOnly = "copy_only"
    case saveOnly = "save_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .autoSmart:
            return "Smart Auto-Paste (Plain for 1 speaker, Labeled for 2+)"
        case .plainText:
            return "Auto-Paste Plain Text at Cursor"
        case .speakerLabeled:
            return "Auto-Paste with Speaker Labels"
        case .copyOnly:
            return "Copy to Clipboard Only"
        case .saveOnly:
            return "Save to History Window Only"
        }
    }
}

enum HotkeyPreset: String, CaseIterable, Codable, Identifiable {
    case optionSpace = "option_space"
    case controlShiftSpace = "ctrl_shift_space"
    case commandShiftY = "cmd_shift_y"
    case optionShiftR = "opt_shift_r"

    var id: String { rawValue }

    var displayString: String {
        switch self {
        case .optionSpace:
            return "⌥ Space"
        case .controlShiftSpace:
            return "⌃⇧ Space"
        case .commandShiftY:
            return "⌘⇧ Y"
        case .optionShiftR:
            return "⌥⇧ R"
        }
    }

    var carbonKeyCode: UInt32 {
        switch self {
        case .optionSpace, .controlShiftSpace:
            return UInt32(kVK_Space)
        case .commandShiftY:
            return UInt32(kVK_ANSI_Y)
        case .optionShiftR:
            return UInt32(kVK_ANSI_R)
        }
    }

    var carbonModifiers: UInt32 {
        switch self {
        case .optionSpace:
            return UInt32(optionKey)
        case .controlShiftSpace:
            return UInt32(controlKey | shiftKey)
        case .commandShiftY:
            return UInt32(cmdKey | shiftKey)
        case .optionShiftR:
            return UInt32(optionKey | shiftKey)
        }
    }
}

enum NotesCLIProvider: String, CaseIterable, Codable, Identifiable {
    case antigravity = "agy"
    case gemini = "gemini"
    case ollama = "ollama"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .antigravity:
            return "Antigravity CLI (agy — Recommended)"
        case .gemini:
            return "Gemini CLI (gemini)"
        case .ollama:
            return "Ollama Local CLI (ollama — 100% Offline)"
        }
    }

    var shortName: String {
        switch self {
        case .antigravity:
            return "Antigravity"
        case .gemini:
            return "Gemini"
        case .ollama:
            return "Ollama"
        }
    }
}

enum MossPrecisionChoice: String, CaseIterable, Codable, Identifiable {
    case int5 = "int5"
    case int8 = "int8"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .int5:
            return "MOSS 0.9B MLX 5-bit (~1.0 GB — Recommended)"
        case .int8:
            return "MOSS 0.9B MLX 8-bit (~1.4 GB — Higher Precision)"
        }
    }
}

struct TranscriptSegmentRecord: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var startTime: Double
    var endTime: Double
    var speakerId: String
    var text: String

    static func formatTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hrs = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    static func formatCompactTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hrs = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    var compactStartLabel: String {
        Self.formatCompactTimestamp(startTime)
    }

    var timeRangeLabel: String {
        "\(Self.formatTimestamp(startTime)) – \(Self.formatTimestamp(endTime))"
    }
}

struct RecordingSession: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var title: String
    var captureMode: CaptureSourceMode
    var audioFileName: String?
    var durationSeconds: Double
    var plainText: String
    var rawMossOutput: String
    var segments: [TranscriptSegmentRecord]
    var speakerAliases: [String: String] = [:]
    var processingSeconds: Double
    var realtimeThroughput: Double
    var modelVariant: String
    var geminiNotes: String? = nil
    var geminiGeneratedAt: Date? = nil

    var uniqueSpeakers: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for seg in segments {
            if seen.insert(seg.speakerId).inserted {
                ordered.append(seg.speakerId)
            }
        }
        return ordered
    }

    private static let compactDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "dd-MM-yy HH:mm"
        return df
    }()

    var compactDateTimeLabel: String {
        Self.compactDateFormatter.string(from: createdAt)
    }

    func displayName(for speakerId: String) -> String {
        if let alias = speakerAliases[speakerId]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !alias.isEmpty {
            return alias
        }
        return speakerId
    }

    func formattedTranscript(includeTimestamps: Bool = true) -> String {
        guard !segments.isEmpty else {
            return plainText
        }
        return segments.map { seg in
            let speaker = displayName(for: seg.speakerId)
            if includeTimestamps {
                return "[\(seg.compactStartLabel)] \(speaker): \(seg.text)"
            } else {
                return "\(speaker): \(seg.text)"
            }
        }.joined(separator: "\n")
    }

    var combinedNotesAndTranscript: String {
        var parts: [String] = ["# \(title) (\(compactDateTimeLabel))"]
        if let notes = geminiNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            parts.append(notes)
        }
        let body = formattedTranscript(includeTimestamps: true)
        if !body.isEmpty {
            parts.append("## Transcript\n\n\(body)")
        }
        return parts.joined(separator: "\n\n")
    }

    func smartPasteText(for behavior: PasteBehavior) -> String {
        switch behavior {
        case .plainText:
            return plainText
        case .speakerLabeled:
            return formattedTranscript(includeTimestamps: false)
        case .autoSmart:
            if uniqueSpeakers.count <= 1 {
                return plainText
            }
            return formattedTranscript(includeTimestamps: false)
        case .copyOnly, .saveOnly:
            return uniqueSpeakers.count <= 1
                ? plainText
                : formattedTranscript(includeTimestamps: false)
        }
    }
}
