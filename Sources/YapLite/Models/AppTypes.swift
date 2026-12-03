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
            return "Solo voice memos & brain dumps"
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
            return "Compressed AAC .m4a (~16 MB/hr, Recommended)"
        case .ramOnly:
            return "Don't Save Audio Files (0 MB, Transcripts Only)"
        case .losslessWAV:
            return "Lossless 16 kHz .wav (~115 MB/hr)"
        }
    }
}

enum PasteBehavior: String, CaseIterable, Codable, Identifiable {
    case saveOnly = "save_only"
    case copyOnly = "copy_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .saveOnly:
            return "Save to Transcript Studio"
        case .copyOnly:
            return "Save & Copy Transcript to Clipboard"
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
    case claude = "claude"
    case codex = "codex"
    case gemini = "gemini"
    case ollama = "ollama"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .antigravity:
            return "Antigravity (agy)"
        case .claude:
            return "Claude Subscription (claude)"
        case .codex:
            return "OpenAI Codex Subscription (codex)"
        case .gemini:
            return "Google Gemini Subscription (gemini)"
        case .ollama:
            return "Ollama Local Models (100% Offline)"
        }
    }

    var shortName: String {
        switch self {
        case .antigravity:
            return "Antigravity"
        case .claude:
            return "Claude"
        case .codex:
            return "Codex"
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
            return "5-bit Standard (~1.0 GB, Recommended)"
        case .int8:
            return "8-bit High Precision (~1.4 GB)"
        }
    }
}

struct PromptTemplate: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var prompt: String
    var isBuiltIn: Bool

    static let meetingNotesID = "builtin-meeting-notes"
    static let cleanProseID = "builtin-clean-prose"
    static let followUpEmailID = "builtin-followup-email"
    static let technicalSpecID = "builtin-technical-spec"

    static var builtInTemplates: [PromptTemplate] {
        [
            PromptTemplate(
                id: meetingNotesID,
                name: "Meeting Notes",
                prompt: GeminiCLIService.defaultPrompt,
                isBuiltIn: true
            ),
            PromptTemplate(
                id: cleanProseID,
                name: "Clean Prose",
                prompt: """
                Rewrite the provided speech-to-text transcript into clean, cohesive, ready-to-use Markdown prose.

                Rules:
                - Strip verbal fillers ("um", "uh", "like", "you know"), false starts, and accidental repetitions.
                - Silently fix obvious speech-to-text phonetic mistakes using surrounding context.
                - Preserve the speaker's exact meaning, voice, tone, and technical terminology. Never add generic AI clichés or invent facts.
                - Break long monologues into logical paragraphs (and clean subheadings or bullets only where structure genuinely helps).
                - Output ONLY the rewritten text without introductory commentary.
                """,
                isBuiltIn: true
            ),
            PromptTemplate(
                id: followUpEmailID,
                name: "Follow-Up Email",
                prompt: """
                Draft a concise, sharp follow-up recap email based strictly on the provided transcript.

                Rules:
                - Start with a `Subject:` line that states the concrete topic and outcome.
                - Keep the opening brief and human, with zero stiff corporate filler ("I hope this email finds you well").
                - Summarize key decisions agreed upon and list clear `- [ ]` next steps with `@Owner` and stated timelines.
                - Never invent commitments, dates, or attendees not grounded in the transcript.
                - Output ONLY the ready-to-send email in Markdown.
                """,
                isBuiltIn: true
            ),
            PromptTemplate(
                id: technicalSpecID,
                name: "Technical Spec & Tasks",
                prompt: """
                Convert this technical discussion or engineering brain dump into a crisp engineering spec and task list.

                Rules:
                - Ground every detail strictly in the transcript; repair phonetic transcription errors for code/system terms.
                - Include `[mm:ss]` timestamp anchors next to key architectural decisions.
                - Omit any section that has no relevant content in the recording.

                Output Format (Markdown):

                ## Context & Problem
                 Concise summary of the system, bug, or feature discussed.

                ## Architecture & Design Decisions
                - Concrete technical choices, trade-offs, and constraints locked in.

                ## Edge Cases & Open Questions
                - Risks, unknowns, or corner cases flagged during the discussion.

                ## Engineering Tasks
                - [ ] **<Concrete implementation or investigation task>** - Owner: `@<Speaker or Me>`
                """,
                isBuiltIn: true
            )
        ]
    }

    static func factoryPrompt(for id: String) -> String? {
        builtInTemplates.first(where: { $0.id == id })?.prompt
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
    var promptOutputs: [String: String]? = nil
    var activePromptID: String? = nil

    func output(for promptID: String, defaultPromptID: String) -> String? {
        if let outputs = promptOutputs, let saved = outputs[promptID], !saved.isEmpty {
            return saved
        }
        // Legacy single-output fallback for sessions created before multi-prompt support
        if (promptOutputs == nil || promptOutputs?.isEmpty == true),
           let legacy = geminiNotes, !legacy.isEmpty {
            if activePromptID == promptID || (activePromptID == nil && promptID == defaultPromptID) {
                return legacy
            }
        }
        return nil
    }

    var hasAnyAIOutput: Bool {
        if let notes = geminiNotes, !notes.isEmpty { return true }
        if let outputs = promptOutputs {
            return outputs.values.contains { !$0.isEmpty }
        }
        return false
    }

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

    var clipboardSummaryText: String {
        uniqueSpeakers.count <= 1
            ? plainText
            : formattedTranscript(includeTimestamps: false)
    }
}
